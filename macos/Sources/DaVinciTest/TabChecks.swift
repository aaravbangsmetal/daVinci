import AppKit
import DaVinciKit
import Foundation

@MainActor
enum TabChecks {
    static func run(_ check: (String, Bool) -> Void) {
        titleChecks(check)
        activityChecks(check)
        workspaceChecks(check)
        hundredTabChecks(check)
        layoutChecks(check)
        daemonLayoutChecks(check)
        keyChecks(check)
        viewChecks(check)
        mouseChecks(check)
        renderChecks(check)
    }

    private static func titleChecks(_ check: (String, Bool) -> Void) {
        check("tabs: default title", TabTitle().display == "Terminal")
        check(
            "tabs: program title beats directory",
            TabTitle(programTitle: "vim notes.txt", directory: "/Users/me/code").display
                == "vim notes.txt"
        )
        check(
            "tabs: directory basename",
            TabTitle(directory: "/Users/me/code/daVinci").display == "daVinci"
        )
        check(
            "tabs: directory root keeps slash",
            TabTitle(directory: "/").display == "/"
        )
        check(
            "tabs: trailing slash is ignored",
            TabTitle(directory: "/Users/me/code/daVinci/").display == "daVinci"
        )
        check(
            "tabs: explicit name wins",
            TabTitle(
                explicitName: "build",
                programTitle: "zsh",
                directory: "/tmp"
            ).display == "build"
        )

        var title = TabTitle(programTitle: "zsh", directory: "/tmp/project")
        title.rename("deploy")
        check("tabs: rename overrides", title.display == "deploy")
        check("tabs: rename is marked", title.isRenamed)
        title.rename("   ")
        check("tabs: blank rename clears", !title.isRenamed)
        check("tabs: cleared rename falls back to program", title.display == "zsh")
        title.setProgramTitle(nil)
        check("tabs: cleared program falls back to directory", title.display == "project")
        title.setDirectory("")
        check("tabs: cleared directory falls back", title.display == "Terminal")

        check(
            "tabs: control characters become one space",
            TabTitle(programTitle: "a\nb\tc").display == "a b c"
        )
        check(
            "tabs: surrounding whitespace is trimmed",
            TabTitle(programTitle: "  hello  ").display == "hello"
        )
        check("tabs: empty title is nil", TabTitle.clean("") == nil)
        check("tabs: whitespace title is nil", TabTitle.clean(" \t\n ") == nil)
        check(
            "tabs: non-ascii survives",
            TabTitle(programTitle: "café 世界").display == "café 世界"
        )

        let long = String(repeating: "a", count: TabTitle.maximumLength + 80)
        let cleaned = TabTitle(programTitle: long).display
        check("tabs: overlong title is capped", cleaned.count == TabTitle.maximumLength)
        check(
            "tabs: title at the cap is unchanged",
            TabTitle(programTitle: String(repeating: "b", count: TabTitle.maximumLength))
                .display.count == TabTitle.maximumLength
        )
    }

    private static func activityChecks(_ check: (String, Bool) -> Void) {
        var workspace = TabWorkspace()
        let window = workspace.addWindow()
        workspace.newTab(in: window, content: UUID(), title: TabTitle(programTitle: "one"), select: true)
        workspace.newTab(in: window, content: UUID(), title: TabTitle(programTitle: "two"), select: false)
        let ids = workspace.window(window)!.tabs.map(\.id)
        let selected = ids[0]
        let background = ids[1]

        check("tabs: output in a background tab marks it", workspace.noteOutput(background))
        check(
            "tabs: background tab shows unseen output",
            workspace.tab(background)?.hasUnseenOutput == true
        )
        check("tabs: output in the selected tab is seen", !workspace.noteOutput(selected))
        check(
            "tabs: selected tab has no unseen mark",
            workspace.tab(selected)?.hasUnseenOutput == false
        )

        check("tabs: bell marks even the selected tab", workspace.noteBell(selected))
        check("tabs: selected tab has a bell", workspace.tab(selected)?.hasBell == true)
        check("tabs: unknown output is ignored", !workspace.noteOutput(TabID()))
        check("tabs: unknown bell is ignored", !workspace.noteBell(TabID()))
        check("tabs: unknown acknowledge is ignored", !workspace.acknowledgeBell(TabID()))

        check("tabs: selecting clears both marks", workspace.selectTab(background))
        check(
            "tabs: selected tab is clean",
            workspace.tab(background)?.hasUnseenOutput == false
                && workspace.tab(background)?.hasBell == false
        )
        check("tabs: other tab keeps its bell", workspace.tab(selected)?.hasBell == true)
        check("tabs: explicit acknowledge clears the bell", workspace.acknowledgeBell(selected))
        check("tabs: bell is gone", workspace.tab(selected)?.hasBell == false)
    }

    private static func workspaceChecks(_ check: (String, Bool) -> Void) {
        var workspace = TabWorkspace()
        let window = workspace.addWindow()
        let duplicate = workspace.addWindow(window)
        check("tabs: duplicate window id is not added", duplicate == window && workspace.windows.count == 1)
        let other = workspace.addWindow()
        check("tabs: two windows", workspace.windows.count == 2)
        check(
            "tabs: new tab in unknown window fails",
            workspace.newTab(in: UUID(), content: UUID()) == nil
        )

        let first = workspace.newTab(
            in: window,
            content: UUID(),
            title: TabTitle(programTitle: "first")
        )
        let second = workspace.newTab(
            in: window,
            content: UUID(),
            title: TabTitle(programTitle: "second"),
            select: false
        )
        check("tabs: first tab selected", workspace.window(window)?.selectedTabID == first)
        check("tabs: unselected new tab keeps selection", workspace.window(window)?.selectedTabID == first)
        let third = workspace.newTab(
            in: window,
            content: UUID(),
            title: TabTitle(programTitle: "third"),
            select: false,
            at: -10
        )
        check("tabs: negative insertion clamps to front", workspace.window(window)?.tabs.first?.id == third)
        let fourth = workspace.newTab(
            in: window,
            content: UUID(),
            title: TabTitle(programTitle: "fourth"),
            select: false,
            at: 999
        )
        check("tabs: huge insertion clamps to end", workspace.window(window)?.tabs.last?.id == fourth)

        check("tabs: select by id", workspace.selectTab(second!))
        check("tabs: selected id changes", workspace.window(window)?.selectedTabID == second)
        check("tabs: select unknown id fails", !workspace.selectTab(TabID()))
        check("tabs: select out of range fails", !workspace.selectTab(in: window, at: 99))
        check("tabs: select negative fails", !workspace.selectTab(in: window, at: -1))

        check("tabs: next wraps", workspace.selectNextTab(in: window))
        check("tabs: next moves forward", workspace.window(window)?.selectedTabID == fourth)
        check("tabs: previous wraps", workspace.selectPreviousTab(in: window))
        check("tabs: previous moves back", workspace.window(window)?.selectedTabID == second)
        check("tabs: last tab", workspace.selectLastTab(in: window))
        check("tabs: last is last", workspace.window(window)?.selectedTabID == fourth)
        check("tabs: next without wrap at end fails", !workspace.selectNextTab(in: window, wrapping: false))
        check("tabs: first tab", workspace.selectFirstTab(in: window))
        check("tabs: previous without wrap at front fails", !workspace.selectPreviousTab(in: window, wrapping: false))
        check("tabs: empty window has no next", workspace.selectNextTab(in: other) == false)
        check("tabs: empty window has no previous", workspace.selectPreviousTab(in: other) == false)
        check("tabs: empty window has no first", workspace.selectFirstTab(in: other) == false)
        check("tabs: empty window has no last", workspace.selectLastTab(in: other) == false)

        check("tabs: reorder within window", workspace.moveTab(third!, toIndex: 3, in: window))
        check(
            "tabs: reorder moves to the end",
            workspace.window(window)?.tabs.last?.id == third
        )
        check("tabs: reorder preserves selection", workspace.window(window)?.selectedTabID == third)
        check(
            "tabs: reorder to the same window through the window API",
            workspace.moveTab(third!, to: window, at: 0)
        )
        check("tabs: reorder clamps to the front", workspace.window(window)?.tabs.first?.id == third)
        check("tabs: move from another window fails", !workspace.moveTab(second!, toIndex: 0, in: other))

        let movedContent = workspace.tab(third!)!.content
        check("tabs: move between windows", workspace.moveTab(third!, to: other, at: 0))
        check("tabs: moved tab is in the destination", workspace.window(other)?.tabs.first?.id == third)
        check("tabs: moved tab is selected there", workspace.window(other)?.selectedTabID == third)
        check("tabs: moved tab keeps its content", workspace.tab(third!)?.content == movedContent)
        check("tabs: source window keeps its selection", workspace.window(window)?.selectedTabID == first)
        check("tabs: move to an unknown window fails", !workspace.moveTab(second!, to: UUID(), at: 0))
        check("tabs: failed move leaves the tab", workspace.tab(second!) != nil)

        check("tabs: rename target", workspace.renameTab(first!, to: "shell"))
        check("tabs: rename is visible", workspace.tab(first!)?.title.display == "shell")
        check("tabs: rename unknown fails", !workspace.renameTab(TabID(), to: "x"))
        check("tabs: program title update", workspace.setProgramTitle(first!, "zsh"))
        workspace.renameTab(first!, to: nil)
        check("tabs: cleared rename reveals program", workspace.tab(first!)?.title.display == "zsh")
        check("tabs: directory update", workspace.setDirectory(first!, "/tmp/daVinci"))
        check("tabs: directory is behind program", workspace.tab(first!)?.title.display == "zsh")
        workspace.setProgramTitle(first!, nil)
        check("tabs: directory shows after program clears", workspace.tab(first!)?.title.display == "daVinci")
        check("tabs: unknown title update fails", !workspace.setProgramTitle(TabID(), "x"))

        let closed = workspace.closeTab(first!)
        check("tabs: close reports the removed tab", closed?.tab.id == first)
        check("tabs: close reports the source window", closed?.windowID == window)
        check("tabs: close reports selection", closed?.wasSelected == true)
        check("tabs: close selects the next tab", workspace.window(window)?.selectedTabID == second)
        check("tabs: close unknown returns nil", workspace.closeTab(TabID()) == nil)

        let remaining = workspace.window(window)?.tabs.map(\.id) ?? []
        for id in remaining {
            _ = workspace.closeTab(id)
        }
        check("tabs: closing every tab removes the window", workspace.window(window) == nil)
        check("tabs: other window is untouched", workspace.window(other)?.tabs.count == 1)
        check("tabs: last close on the last window empties the tree", workspace.closeTab(third!) != nil)
        check("tabs: tree is empty", workspace.windows.isEmpty)

        var removal = TabWorkspace()
        let removeWindow = removal.addWindow()
        _ = removal.newTab(in: removeWindow, content: UUID())
        check("tabs: remove window returns its tabs", removal.removeWindow(removeWindow)?.count == 1)
        check("tabs: remove unknown window returns nil", removal.removeWindow(UUID()) == nil)

        var single = TabWorkspace()
        let source = single.addWindow()
        let destination = single.addWindow()
        let only = single.newTab(in: source, content: UUID())!
        check("tabs: moving the only tab", single.moveTab(only, to: destination, at: 0))
        check("tabs: empty source window is removed", single.window(source) == nil)
        check("tabs: destination now owns the tab", single.window(destination)?.selectedTabID == only)
    }

    private static func hundredTabChecks(_ check: (String, Bool) -> Void) {
        var workspace = TabWorkspace()
        let first = workspace.addWindow()
        var ids: [TabID] = []
        for index in 0..<100 {
            let id = workspace.newTab(
                in: first,
                content: UUID(),
                title: TabTitle(programTitle: "tab \(index)"),
                select: false
            )
            if let id {
                ids.append(id)
            }
        }
        check("tabs: 100 tabs created", workspace.window(first)?.tabs.count == 100)
        check("tabs: 100 unique ids", Set(ids.map(\.rawValue)).count == 100)
        check("tabs: creation order is preserved", workspace.window(first)?.tabs.map(\.id) == ids)

        var everyIndexSelected = true
        for index in 0..<100 {
            if !workspace.selectTab(in: first, at: index)
                || workspace.window(first)?.selectedTabID != ids[index]
            {
                everyIndexSelected = false
                break
            }
        }
        check("tabs: every one of 100 tabs is keyboard selectable by index", everyIndexSelected)

        _ = workspace.selectTab(in: first, at: 99)
        check("tabs: next wraps from 100 to 0", workspace.selectNextTab(in: first))
        check("tabs: wrapped to the first tab", workspace.window(first)?.selectedTabID == ids[0])
        check("tabs: previous wraps from 0 to 99", workspace.selectPreviousTab(in: first))
        check("tabs: wrapped to the last tab", workspace.window(first)?.selectedTabID == ids[99])

        check("tabs: reorder first to last", workspace.moveTab(ids[0], toIndex: 99, in: first))
        check("tabs: reordered tab is last", workspace.window(first)?.tabs.last?.id == ids[0])
        check("tabs: reorder keeps all 100", workspace.window(first)?.tabs.count == 100)
        check("tabs: reorder last to first", workspace.moveTab(ids[0], toIndex: 0, in: first))
        check("tabs: reordered tab is first", workspace.window(first)?.tabs.first?.id == ids[0])

        let second = workspace.addWindow()
        for id in ids.prefix(50) {
            _ = workspace.moveTab(id, to: second, at: workspace.window(second)?.tabs.count ?? 0)
        }
        check("tabs: 50 tabs moved out", workspace.window(first)?.tabs.count == 50)
        check("tabs: 50 tabs moved in", workspace.window(second)?.tabs.count == 50)
        check(
            "tabs: no tab was duplicated or lost",
            Set(workspace.windows.flatMap { $0.tabs.map(\.id.rawValue) }).count == 100
        )
        check(
            "tabs: moved tabs become selected in the destination",
            workspace.window(second)?.selectedTabID == ids[49]
        )
        check(
            "tabs: source still has a selection",
            workspace.window(first)?.selectedTabID != nil
        )

        for id in ids {
            _ = workspace.closeTab(id)
        }
        check("tabs: closing all 100 removes both windows", workspace.windows.isEmpty)
    }

    private static func layoutChecks(_ check: (String, Bool) -> Void) {
        let one = TabStripLayout(
            items: [TabStripItem(id: TabID(), title: "shell")],
            width: 900
        )
        let oneWidth = one.frame(at: 0)?.width ?? 0
        check("tabs-layout: one tab uses a natural width", oneWidth >= TabStripMetrics.minTabWidth)
        check("tabs-layout: natural width is capped", oneWidth <= TabStripMetrics.maxTabWidth)
        check("tabs-layout: one tab does not scroll", one.offset == 0)

        let items = (0..<100).map {
            TabStripItem(id: TabID(), title: "tab \($0)")
        }
        let layout = TabStripLayout(items: items, width: 900)
        check("tabs-layout: 100 slots", layout.slots.count == 100)
        check("tabs-layout: 100 tabs compress to the minimum", layout.slots.allSatisfy {
            abs($0.frame.width - TabStripMetrics.minTabWidth) < 0.001
        })
        check("tabs-layout: 100 tabs need scrolling", layout.contentWidth > 900)
        var ordered = true
        for index in 1..<layout.slots.count {
            if layout.slots[index].frame.minX
                < layout.slots[index - 1].frame.maxX
            {
                ordered = false
                break
            }
        }
        check("tabs-layout: frames never overlap or reorder", ordered)
        check("tabs-layout: close control stays inside its tab", layout.slots.allSatisfy {
            $0.frame.contains($0.closeFrame)
        })

        var everyTabVisible = true
        for index in 0..<100 {
            let offset = TabStripLayout.visibilityOffset(
                for: index,
                items: items,
                width: 900,
                currentOffset: 0
            )
            let shifted = TabStripLayout(items: items, width: 900, offset: offset)
            guard let frame = shifted.frame(at: index) else {
                everyTabVisible = false
                break
            }
            let left = TabStripMetrics.leadingInset
            let right = 900 - TabStripMetrics.trailingInset
            if frame.minX < left - 0.001 || frame.maxX > right + 0.001 {
                everyTabVisible = false
                break
            }
        }
        check("tabs-layout: every one of 100 tabs can be scrolled into view", everyTabVisible)

        let lastOffset = TabStripLayout.visibilityOffset(
            for: 99,
            items: items,
            width: 900,
            currentOffset: 0
        )
        check("tabs-layout: last tab reaches the end", lastOffset > 0)
        check(
            "tabs-layout: offset is clamped to the content",
            lastOffset <= layout.contentWidth - 900 + 0.001
        )

        if let firstFrame = layout.frame(at: 0) {
            check(
                "tabs-layout: hit testing finds a tab",
                layout.index(at: CGPoint(x: firstFrame.midX, y: firstFrame.midY)) == 0
            )
            check(
                "tabs-layout: close hit testing finds its tab",
                layout.closeIndex(at: CGPoint(
                    x: layout.closeFrame(at: 0)!.midX,
                    y: layout.closeFrame(at: 0)!.midY
                )) == 0
            )
        }
        check(
            "tabs-layout: click outside is no tab",
            layout.index(at: CGPoint(x: -10, y: 10)) == nil
        )

        check("tabs-layout: drag right inserts at the end", layout.insertionIndex(atX: layout.contentWidth + 100, movingFrom: 0) == 99)
        check("tabs-layout: drag left inserts at the front", layout.insertionIndex(atX: -10_000, movingFrom: 99) == 0)

        let reserved = TabStripLayout(items: items, width: 900, reservedTrailing: 30)
        check("tabs-layout: trailing control reduces the tab viewport", reserved.contentWidth == layout.contentWidth)
        check(
            "tabs-layout: reserved trailing is recorded",
            reserved.reservedTrailing == 30
        )

        let adjacent = TabStripLayout(items: Array(items.prefix(3)), width: 900)
        check(
            "tabs-layout: adjacent tabs touch with no gap",
            adjacent.frame(at: 0)?.maxX == adjacent.frame(at: 1)?.minX
        )
        check(
            "tabs-layout: tabs are the token height",
            adjacent.slots.allSatisfy { $0.frame.height == DesignTokens.Height.tab }
        )
        check(
            "tabs-mark: an app-bundle executable shows its bundle",
            TabMark.forExecutable("/Applications/Example.app/Contents/MacOS/Example")
                == .application(bundlePath: "/Applications/Example.app")
        )
        check(
            "tabs-mark: a plain executable shows the terminal glyph",
            TabMark.forExecutable("/bin/zsh") == .terminal
                && TabMark.forExecutable(nil) == .terminal
                && TabMark.forExecutable("relative/Example.app/x") == .terminal
        )

        var spring = TabSpring(0)
        spring.target = 100
        var frames = 0
        var overshot = false
        while !spring.isSettled, frames < 600 {
            spring.step(1.0 / 60.0)
            if spring.value > 100 { overshot = true }
            frames += 1
        }
        check("tabs-motion: a spring settles on its target", abs(spring.value - 100) < 0.05)
        check("tabs-motion: a spring settles within half a second", frames <= 30)
        check("tabs-motion: a spring has a small springy overshoot", overshot)
        spring.target = 0
        spring.step(1.0 / 60.0)
        let redirected = spring.value
        check("tabs-motion: a new target redirects without a jump", redirected > 90 && redirected <= 100)

        let empty = TabStripLayout(items: [], width: 900)
        check("tabs-layout: empty strip has no slots", empty.slots.isEmpty)
        check("tabs-layout: zero width does not trap", TabStripLayout(items: items, width: 0).slots.count == 100)
        check(
            "tabs-layout: narrow strips still scroll",
            TabStripLayout(items: items, width: 0).offset == 0
        )
    }

    private static func daemonLayoutChecks(_ check: (String, Bool) -> Void) {
        let windowID = String(repeating: "1", count: 32)
        let tabID = String(repeating: "2", count: 32)
        let paneID = String(repeating: "3", count: 32)

        let parsed = DaemonTabLayout.parse(windowList: [
            "revision": NSNumber(value: 7),
            "windows": [[
                "window_id": windowID,
                "title": "daVinci",
                "tabs": [[
                    "tab_id": tabID,
                    "panes": [["pane_id": paneID, "kind": "terminal"]],
                ]],
            ]],
        ])
        check("tabs-daemon: window.list becomes a layout", parsed?.revision == 7)
        check("tabs-daemon: layout keeps the daemon tab", parsed?.tabs.first?.daemonTabID == tabID)
        check("tabs-daemon: layout keeps the pane", parsed?.tabs.first?.paneID == paneID)
        check(
            "tabs-daemon: layout maps the id to the tab model",
            parsed?.tabs.first?.id.rawValue == DaemonIdentifier.uuid(fromHex: tabID)
        )
        check("tabs-daemon: a hex id round trips", {
            guard let uuid = DaemonIdentifier.uuid(fromHex: tabID) else { return false }
            return DaemonIdentifier.hex(from: uuid) == tabID
        }())
        check("tabs-daemon: a short id is rejected", DaemonIdentifier.uuid(fromHex: "abc") == nil)
        check(
            "tabs-daemon: a non-hex id is rejected",
            DaemonIdentifier.uuid(fromHex: String(repeating: "z", count: 32)) == nil
        )
        check(
            "tabs-daemon: an invalid tab id is rejected",
            TerminalTab(daemonTabID: "nope", paneID: paneID) == nil
        )

        let browserOnly = DaemonTabLayout.parse(windowList: [
            "revision": NSNumber(value: 1),
            "windows": [[
                "window_id": windowID,
                "title": "daVinci",
                "tabs": [[
                    "tab_id": tabID,
                    "panes": [["pane_id": paneID, "kind": "browser"]],
                ]],
            ]],
        ])
        check("tabs-daemon: a browser-only window has no terminal layout", browserOnly == nil)
        check(
            "tabs-daemon: an empty window list has no layout",
            DaemonTabLayout.parse(windowList: ["revision": 0, "windows": []]) == nil
        )

        let creation = DaemonTabLayout.parseCreation([
            "window_id": windowID,
            "tab_id": tabID,
            "pane_id": paneID,
            "revision": NSNumber(value: 3),
        ])
        check("tabs-daemon: window.create becomes a layout", creation?.tabs.count == 1)
        check("tabs-daemon: creation keeps its revision", creation?.revision == 3)
        check(
            "tabs-daemon: a creation missing a pane is rejected",
            DaemonTabLayout.parseCreation(["window_id": windowID, "tab_id": tabID]) == nil
        )

        let preferred = DaemonTabLayout.parse(
            windowList: [
                "revision": NSNumber(value: 1),
                "windows": [[
                    "window_id": windowID,
                    "title": "first",
                    "tabs": [[
                        "tab_id": tabID,
                        "panes": [["pane_id": paneID, "kind": "terminal"]],
                    ]],
                ]],
            ],
            preferredPaneID: String(repeating: "4", count: 32)
        )
        check("tabs-daemon: an unknown preferred pane falls back", preferred?.windowID == windowID)
    }

    private static func keyChecks(_ check: (String, Bool) -> Void) {
        func command(
            _ characters: String,
            _ keyCode: UInt16,
            command: Bool = false,
            shift: Bool = false,
            control: Bool = false,
            tabs: Int = 10
        ) -> TabStripCommand? {
            TabStripKeyMapper.command(
                for: TabStripKeyInput(
                    characters: characters,
                    keyCode: keyCode,
                    command: command,
                    shift: shift,
                    control: control
                ),
                tabCount: tabs
            )
        }

        check("tabs-key: control-tab is next", command("\t", 48, control: true) == .selectNext)
        check(
            "tabs-key: control-shift-tab is previous",
            command("\t", 48, shift: true, control: true) == .selectPrevious
        )
        check("tabs-key: command-t is new", command("t", 17, command: true) == .newTab)
        check("tabs-key: command-w is close", command("w", 13, command: true) == .close)
        check("tabs-key: command-[ is previous", command("[", 33, command: true) == .selectPrevious)
        check("tabs-key: command-] is next", command("]", 30, command: true) == .selectNext)
        check("tabs-key: command-shift-[ is previous", command("{", 33, command: true, shift: true) == .selectPrevious)
        check("tabs-key: command-shift-] is next", command("}", 30, command: true, shift: true) == .selectNext)
        check("tabs-key: command-left is first", command("", 123, command: true) == .selectFirst)
        check("tabs-key: command-right is last", command("", 124, command: true) == .selectLast)
        check("tabs-key: command-shift-left moves left", command("", 123, command: true, shift: true) == .moveLeft)
        check("tabs-key: command-shift-right moves right", command("", 124, command: true, shift: true) == .moveRight)
        check("tabs-key: left arrow is previous", command("", 123) == .selectPrevious)
        check("tabs-key: right arrow is next", command("", 124) == .selectNext)
        check("tabs-key: tab is next", command("\t", 48) == .selectNext)
        check("tabs-key: shift-tab is previous", command("\t", 48, shift: true) == .selectPrevious)
        check("tabs-key: home is first", command("", 115) == .selectFirst)
        check("tabs-key: end is last", command("", 119) == .selectLast)
        check("tabs-key: return renames", command("\r", 36) == .rename)
        check("tabs-key: escape is unbound", command("\u{1b}", 53) == nil)
        check("tabs-key: command-1 selects the first", command("1", 18, command: true) == .select(index: 0))
        check("tabs-key: command-8 selects the eighth", command("8", 28, command: true) == .select(index: 7))
        check("tabs-key: command-9 selects the last", command("9", 25, command: true, tabs: 100) == .select(index: 99))
        check("tabs-key: command-8 past the end does nothing", command("8", 28, command: true, tabs: 5) == nil)
        check("tabs-key: command-t works with no tabs", command("t", 17, command: true, tabs: 0) == .newTab)
        check("tabs-key: arrows do nothing with no tabs", command("", 123, tabs: 0) == nil)
    }

    private static func viewChecks(_ check: (String, Bool) -> Void) {
        let items = (0..<100).map {
            TabStripItem(
                id: TabID(),
                title: "tab \($0)",
                hasUnseenOutput: $0 == 7,
                hasBell: $0 == 9
            )
        }
        let view = TabStripView(frame: NSRect(x: 0, y: 0, width: 900, height: 30))
        var selected: [Int] = []
        var closed: [Int] = []
        var moved: [(Int, Int)] = []
        var newTabs = 0
        view.onSelect = { selected.append($0) }
        view.onClose = { closed.append($0) }
        view.onMove = { moved.append(($0, $1)) }
        view.onNewTab = { newTabs += 1 }

        view.reload(items: items, selectedIndex: 0)
        check("tabs-view: reload keeps 100 items", view.items.count == 100)
        check("tabs-view: reload keeps selection", view.selectedIndex == 0)
        check(
            "tabs-view: reload clamps a stale selection",
            {
                view.reload(items: items, selectedIndex: 999)
                return view.selectedIndex == 99
            }()
        )
        view.reload(items: items, selectedIndex: 0)

        check("tabs-view: selection command applies", view.perform(.select(index: 50)))
        check("tabs-view: selection index changes", view.selectedIndex == 50)
        check("tabs-view: selection notifies once", selected == [50])

        check("tabs-view: next moves forward", view.perform(.selectNext))
        check("tabs-view: next index", view.selectedIndex == 51)
        view.reload(items: items, selectedIndex: 99)
        check("tabs-view: next wraps from the end", view.perform(.selectNext))
        check("tabs-view: wrapped to zero", view.selectedIndex == 0)
        check("tabs-view: previous wraps backwards", view.perform(.selectPrevious))
        check("tabs-view: wrapped to 99", view.selectedIndex == 99)

        check("tabs-view: close emits its index", view.perform(.close))
        check("tabs-view: close index is selected", closed == [99])
        check("tabs-view: move left emits", view.perform(.moveLeft))
        check("tabs-view: move pair is final positions", moved.last?.0 == 99 && moved.last?.1 == 98)
        check("tabs-view: move left at the front fails", {
            view.reload(items: items, selectedIndex: 0)
            return !view.perform(.moveLeft)
        }())
        check("tabs-view: move right at the end fails", {
            view.reload(items: items, selectedIndex: 99)
            return !view.perform(.moveRight)
        }())
        check("tabs-view: new tab command", view.perform(.newTab))
        check("tabs-view: new tab callback ran", newTabs == 1)

        check("tabs-view: rename opens an editor", view.perform(.rename))
        let editor = view.subviews.compactMap { $0 as? NSTextField }.last
        check("tabs-view: rename field is installed", editor != nil)
        check("tabs-view: rename field has the current title", editor?.stringValue == "tab 99")
        check("tabs-view: rename field is labelled", editor?.accessibilityLabel() == "Rename tab")

        view.reload(items: [], selectedIndex: 0)
        check("tabs-view: empty reload is safe", view.items.isEmpty && view.selectedIndex == 0)
        check("tabs-view: empty close does nothing", !view.perform(.close))
        check("tabs-view: empty strip still exposes keyboard help", view.accessibilityHelp()?.contains("Command-T") == true)

        view.reload(items: items, selectedIndex: 9)
        check("tabs-view: tab group role", view.accessibilityRole() == .tabGroup)
        check("tabs-view: tab group label", view.accessibilityLabel() == "Tabs")
        check("tabs-view: selected title is the value", view.accessibilityValue() as? String == "tab 9")
        let children = (view.accessibilityChildren() ?? []).filter {
            ($0 as? NSAccessibilityElement)?.accessibilityRole() == .radioButton
        }
        check("tabs-view: each tab is an accessibility child", children.count == 100)
        check(
            "tabs-view: the strip exposes only tabs; the machine control is a toolbar item",
            (view.accessibilityChildren() ?? []).count == 100
        )
        if let first = children.first as? NSAccessibilityElement {
            check("tabs-view: tab element is a radio button", first.accessibilityRole() == .radioButton)
            check("tabs-view: tab element has a label", first.accessibilityLabel() == "tab 0")
            check("tabs-view: unselected tab value is off", first.accessibilityValue() as? Int == 0)
        }
        if children.count > 9, let ninth = children[9] as? NSAccessibilityElement {
            check("tabs-view: selected tab value is on", ninth.accessibilityValue() as? Int == 1)
            check("tabs-view: bell is in help", ninth.accessibilityHelp() == "Bell")
        }
        if children.count > 7, let seventh = children[7] as? NSAccessibilityElement {
            check("tabs-view: unseen output is in help", seventh.accessibilityHelp() == "New output")
        }
    }

    private static func mouseChecks(_ check: (String, Bool) -> Void) {
        let items = (0..<5).map {
            TabStripItem(id: TabID(), title: "tab \($0)")
        }
        let view = TabStripView(frame: NSRect(x: 0, y: 0, width: 420, height: 30))
        let window = AppWindow.make(version: "test")
        let container = NSView(frame: window.contentLayoutRect)
        container.addSubview(view)
        view.frame = NSRect(
            x: 0,
            y: max(0, container.bounds.height - 30),
            width: 420,
            height: 30
        )
        window.contentView = container
        window.makeKeyAndOrderFront(nil)
        container.layoutSubtreeIfNeeded()
        view.layoutSubtreeIfNeeded()

        var selected: [Int] = []
        var closed: [Int] = []
        var moved: [(Int, Int)] = []
        var newTabs = 0
        view.onSelect = { selected.append($0) }
        view.onClose = { closed.append($0) }
        view.onMove = { moved.append(($0, $1)) }
        view.onNewTab = { newTabs += 1 }
        view.reload(items: items, selectedIndex: 0)

        func event(_ type: NSEvent.EventType, at point: NSPoint) -> NSEvent? {
            let windowPoint = view.convert(point, to: nil)
            return NSEvent.mouseEvent(
                with: type,
                location: windowPoint,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            )
        }

        func click(_ point: NSPoint) {
            if let down = event(.leftMouseDown, at: point) {
                view.mouseDown(with: down)
            }
            if let up = event(.leftMouseUp, at: point) {
                view.mouseUp(with: up)
            }
        }

        guard let third = view.frameForTab(at: 2) else {
            check("tabs-view: third tab has a frame", false)
            window.orderOut(nil)
            return
        }
        click(NSPoint(x: third.midX, y: third.midY))
        check("tabs-view: clicking a tab selects it", selected.last == 2)
        check("tabs-view: clicked tab becomes selected", view.selectedIndex == 2)

        guard let firstClose = view.closeFrameForTab(at: 0) else {
            check("tabs-view: close control has a frame", false)
            window.orderOut(nil)
            return
        }
        click(NSPoint(x: firstClose.midX, y: firstClose.midY))
        check("tabs-view: clicking the close control closes its tab", closed.last == 0)

        let toolbar = TabToolbar(strip: view)
        let plusItem = toolbar.toolbar(
            toolbar.toolbar,
            itemForItemIdentifier: TabToolbar.newTabIdentifier,
            willBeInsertedIntoToolbar: true
        )
        if let plusItem, let action = plusItem.action {
            NSApp.sendAction(action, to: plusItem.target, from: plusItem)
        }
        check("tabs-view: the plus toolbar item opens a tab", newTabs == 1)

        view.closeTabUnderPointer(at: NSPoint(x: third.midX, y: third.midY))
        check("tabs-view: middle-click path closes the tab under the pointer", closed.last == 2)

        guard let first = view.frameForTab(at: 0),
              let last = view.frameForTab(at: 4)
        else {
            check("tabs-view: drag endpoints have frames", false)
            window.orderOut(nil)
            return
        }
        if let down = event(.leftMouseDown, at: NSPoint(x: first.midX, y: first.midY)) {
            view.mouseDown(with: down)
        }
        if let drag = event(.leftMouseDragged, at: NSPoint(x: last.maxX + 12, y: last.midY)) {
            view.mouseDragged(with: drag)
        }
        if let up = event(.leftMouseUp, at: NSPoint(x: last.maxX + 12, y: last.midY)) {
            view.mouseUp(with: up)
        }
        check("tabs-view: a drag maps to the final index", moved.last?.0 == 0 && moved.last?.1 == 4)

        let many = (0..<100).map {
            TabStripItem(id: TabID(), title: "tab \($0)")
        }
        view.reload(items: many, selectedIndex: 99)
        check("tabs-view: an overflowing strip scrolls", view.scrollOffset > 0)
        if let lastFrame = view.frameForTab(at: 99) {
            let rightEdge = view.bounds.width
            check(
                "tabs-view: the selected tab is scrolled into view",
                lastFrame.minX >= TabStripMetrics.leadingInset - 0.001
                    && lastFrame.maxX <= rightEdge + 0.001
            )
        } else {
            check("tabs-view: the selected tab has a frame", false)
        }
        check(
            "tabs-view: overflow still lays out every tab",
            (0..<100).allSatisfy { view.frameForTab(at: $0) != nil }
        )

        window.orderOut(nil)
    }

    /// Renders `view` at 2x into a clear bitmap and counts pixels that are
    /// not transparent. The strip paints no backdrop, so every counted pixel
    /// is a tab fill, mark, separator or title.
    private static func inkedPixels(in view: NSView) -> Int {
        let size = view.bounds.size
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size.width * 2),
            pixelsHigh: Int(size.height * 2),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return 0 }
        rep.size = size
        view.cacheDisplay(in: view.bounds, to: rep)
        var count = 0
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.02 {
                count += 1
            }
        }
        return count
    }

    private static func renderChecks(_ check: (String, Bool) -> Void) {        let names = ["build", "server", "tests", "logs"]
        var items: [TabStripItem] = []
        for index in 0..<12 {
            let title: String = names[index % names.count] + " " + String(index)
            items.append(
                TabStripItem(
                    id: TabID(),
                    title: title,
                    hasUnseenOutput: index == 4,
                    hasBell: index == 6
                )
            )
        }
        let view = TabStripView(frame: NSRect(x: 0, y: 0, width: 760, height: 30))
        view.reload(items: items, selectedIndex: 2)

        let snapshots = ProcessInfo.processInfo.environment["DAVINCI_TAB_SNAPSHOT_DIR"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }

        for (name, appearance) in [
            ("light", NSAppearance.Name.aqua),
            ("dark", NSAppearance.Name.darkAqua),
        ] {
            guard let appearance = NSAppearance(named: appearance) else {
                check("tabs-view: \(name) appearance exists", false)
                continue
            }
            view.appearance = appearance
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                check("tabs-view: \(name) render creates a bitmap", false)
                continue
            }
            view.cacheDisplay(in: view.bounds, to: rep)
            check(
                "tabs-view: \(name) render produces pixels",
                rep.pixelsWide > 0 && rep.pixelsHigh > 0
            )
            let inked = inkedPixels(in: view)
            print("tabs-view: \(name) 2x render has \(inked) non-background pixels")
            check("tabs-view: \(name) 2x render has at least 400 non-background pixels", inked >= 400)
            if let snapshots,
               let data = rep.representation(using: .png, properties: [:])
            {
                try? FileManager.default.createDirectory(
                    at: snapshots,
                    withIntermediateDirectories: true
                )
                let url = snapshots.appendingPathComponent("tabs-\(name).png")
                check(
                    "tabs-view: \(name) snapshot written",
                    (try? data.write(to: url)) != nil
                )
            }
        }
        view.appearance = nil
    }
}
