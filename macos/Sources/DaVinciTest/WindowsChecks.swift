import AppKit
import DaVinciKit
import Foundation
@testable import Workspace

@MainActor
enum WindowsChecks {
    static func run(_ check: (String, Bool) -> Void) {
        sceneChecks(check)
        sharingChecks(check)
        moveChecks(check)
        closeChecks(check)
        stageChecks(check)
        menuChecks(check)
        workspaceChecks(check)
        appKitChecks(check)
        windowChromeChecks(check)
        errorChecks(check)
    }

    private struct Fixture {
        var scene = WindowScene()
        var w1 = WindowID()
        var w2 = WindowID()
        var tab1 = TabID()
        var tab2 = TabID()
        var tab3 = TabID()
        var pane1 = PaneID()
        var pane2 = PaneID()
        var pane3 = PaneID()
    }

    private static func fixture() throws -> Fixture {
        var result = Fixture()
        result.w1 = result.scene.createWindow(title: "Build")
        (result.tab1, result.pane1) = try result.scene.createTabWithPane(
            in: result.w1,
            tabTitle: "shell",
            paneTitle: "zsh"
        )
        (result.tab2, result.pane2) = try result.scene.createTabWithPane(
            in: result.w1,
            tabTitle: "logs",
            paneTitle: "tail"
        )
        result.w2 = result.scene.createWindow(title: "Editor")
        (result.tab3, result.pane3) = try result.scene.createTabWithPane(
            in: result.w2,
            tabTitle: "editor",
            paneTitle: "vim"
        )
        return result
    }

    private static func sceneChecks(_ check: (String, Bool) -> Void) {
        do {
            var fixture = try Self.fixture()
            check("windows: fixture is structurally sound", fixture.scene.invariantViolations().isEmpty)
            check("windows: menu order follows creation", fixture.scene.menuOrder == [fixture.w1, fixture.w2])
            check(
                "windows: the last created tab is selected",
                fixture.scene.window(fixture.w1)?.selectedTabID == fixture.tab2
                    && fixture.scene.window(fixture.w2)?.selectedTabID == fixture.tab3
            )

            let hidden = try fixture.scene.hideWindow(fixture.w1)
            check("windows: hiding a window reports it", hidden == [.windowHidden(fixture.w1)])
            check(
                "windows: hiding keeps every tab and pane",
                fixture.scene.window(fixture.w1)?.tabIDs == [fixture.tab1, fixture.tab2]
                    && fixture.scene.pane(fixture.pane1) != nil
                    && fixture.scene.pane(fixture.pane2) != nil
            )
            check(
                "windows: a hidden window is listed",
                fixture.scene.hiddenWindows == [
                    HiddenWindowEntry(id: fixture.w1, title: "Build", isFullScreen: false)
                ]
            )
            check("windows: hiding is idempotent", (try fixture.scene.hideWindow(fixture.w1)).isEmpty)
            check("windows: hiding leaves the scene sound", fixture.scene.invariantViolations().isEmpty)

            let shown = try fixture.scene.showWindow(fixture.w1)
            check("windows: showing a window reports it", shown == [.windowShown(fixture.w1)])
            check("windows: showing empties the hidden list", fixture.scene.hiddenWindows.isEmpty)
            check("windows: showing is idempotent", (try fixture.scene.showWindow(fixture.w1)).isEmpty)
        } catch {
            check("windows: scene fixture built", false)
        }
    }

    private static func sharingChecks(_ check: (String, Bool) -> Void) {
        do {
            var fixture = try Self.fixture()
            let attached = try fixture.scene.attachTab(fixture.tab1, to: fixture.w2)
            check(
                "windows: a tab can appear in a second window",
                attached == [.tabAttached(fixture.tab1, fixture.w2)]
                    && fixture.scene.windowsShowing(fixture.tab1) == [fixture.w1, fixture.w2]
            )
            check(
                "windows: attaching a tab keeps the second window's selection",
                fixture.scene.window(fixture.w2)?.selectedTabID == fixture.tab3
            )
            check("windows: a shared tab is still sound", fixture.scene.invariantViolations().isEmpty)
            check(
                "windows: attaching twice is inert",
                (try fixture.scene.attachTab(fixture.tab1, to: fixture.w2)).isEmpty
            )

            let detached = try fixture.scene.detachTab(fixture.tab1, from: fixture.w2)
            check(
                "windows: one view of a shared tab can detach",
                detached == [.tabDetached(fixture.tab1, fixture.w2)]
                    && fixture.scene.windowsShowing(fixture.tab1) == [fixture.w1]
                    && fixture.scene.pane(fixture.pane1) != nil
            )
            check("windows: detaching keeps the scene sound", fixture.scene.invariantViolations().isEmpty)

            let stranded = strandedError {
                try fixture.scene.detachTab(fixture.tab1, from: fixture.w1)
            }
            check(
                "windows: the last view cannot detach and strand a program",
                stranded == .tabWouldStrand(fixture.tab1)
            )
        } catch {
            check("windows: sharing fixture built", false)
        }
    }

    private static func moveChecks(_ check: (String, Bool) -> Void) {
        do {
            var fixture = try Self.fixture()
            let changes = try fixture.scene.movePane(fixture.pane1, toTab: fixture.tab3)
            check(
                "windows: moving a pane reports the move",
                changes.contains(.paneMoved(fixture.pane1, from: fixture.tab1, to: fixture.tab3))
            )
            check(
                "windows: moving a pane keeps its identity and program",
                fixture.scene.pane(fixture.pane1) != nil
                    && fixture.scene.paneTab(fixture.pane1) == fixture.tab3
            )
            check(
                "windows: an emptied source tab leaves every window",
                fixture.scene.tab(fixture.tab1) == nil
                    && fixture.scene.window(fixture.w1)?.tabIDs == [fixture.tab2]
            )
            check(
                "windows: moving never hands a program to closing",
                !changes.contains { change in
                    if case .paneHandedToClosing = change { return true }
                    return false
                }
            )
            check("windows: moving keeps the scene sound", fixture.scene.invariantViolations().isEmpty)
            check(
                "windows: moving to the same tab is inert",
                (try fixture.scene.movePane(fixture.pane1, toTab: fixture.tab3)).isEmpty
            )

            let lastChanges = try fixture.scene.movePane(fixture.pane2, toTab: fixture.tab3)
            check(
                "windows: moving the last pane closes only the empty window",
                fixture.scene.window(fixture.w1) == nil
                    && fixture.scene.menuOrder == [fixture.w2]
                    && lastChanges.contains(.windowClosed(fixture.w1))
            )
            check(
                "windows: the moved program is still running",
                fixture.scene.pane(fixture.pane2) != nil
                    && fixture.scene.paneTab(fixture.pane2) == fixture.tab3
            )
            check("windows: closing an empty window releases nothing", !lastChanges.contains { change in
                if case .paneHandedToClosing = change { return true }
                return false
            })
            check("windows: moving the last pane stays sound", fixture.scene.invariantViolations().isEmpty)

            let toWindow = try fixture.scene.movePane(fixture.pane1, toWindow: fixture.w2)
            check(
                "windows: moving to a window uses its selected tab",
                toWindow.isEmpty && fixture.scene.paneTab(fixture.pane1) == fixture.tab3
            )

            let emptyWindow = fixture.scene.createWindow(title: "New")
            let intoEmpty = try fixture.scene.movePane(fixture.pane3, toWindow: emptyWindow)
            check(
                "windows: moving into an empty window creates its tab",
                fixture.scene.pane(fixture.pane3) != nil
                    && fixture.scene.window(emptyWindow)?.tabIDs.count == 1
                    && fixture.scene.paneTab(fixture.pane3)
                        == fixture.scene.window(emptyWindow)?.selectedTabID
                    && intoEmpty.contains(.paneMoved(
                        fixture.pane3,
                        from: fixture.tab3,
                        to: fixture.scene.window(emptyWindow)!.tabIDs[0]
                    ))
            )
            if let tabID = fixture.scene.window(emptyWindow)?.tabIDs.first,
               let tab = fixture.scene.tab(tabID) {
                check(
                    "windows: a created tab has no fixed title",
                    tab.title.isEmpty
                )
            } else {
                check("windows: a created tab has no fixed title", false)
            }
            check(
                "windows: moving into an empty window stays sound",
                fixture.scene.invariantViolations().isEmpty
            )
        } catch {
            check("windows: move fixture built", false)
        }
    }

    private static func closeChecks(_ check: (String, Bool) -> Void) {
        do {
            var fixture = try Self.fixture()
            let changes = try fixture.scene.closeWindow(fixture.w1)
            check(
                "windows: closing a window hands its panes to closing",
                changes.contains(.paneHandedToClosing(fixture.pane1))
                    && changes.contains(.paneHandedToClosing(fixture.pane2))
                    && changes.contains(.windowClosed(fixture.w1))
            )
            check(
                "windows: closing removes only that window's view",
                fixture.scene.window(fixture.w1) == nil
                    && fixture.scene.pane(fixture.pane3) != nil
                    && fixture.scene.menuOrder == [fixture.w2]
            )
            check("windows: closing keeps the scene sound", fixture.scene.invariantViolations().isEmpty)

            var sharedFixture = try Self.fixture()
            _ = try sharedFixture.scene.attachTab(sharedFixture.tab1, to: sharedFixture.w2)
            let sharedChanges = try sharedFixture.scene.closeWindow(sharedFixture.w1)
            check(
                "windows: closing one view of a shared tab keeps the program",
                !sharedChanges.contains(.paneHandedToClosing(sharedFixture.pane1))
                    && sharedFixture.scene.pane(sharedFixture.pane1) != nil
                    && sharedFixture.scene.windowsShowing(sharedFixture.tab1) == [sharedFixture.w2]
            )
            check(
                "windows: closing the other view releases the shared tab",
                sharedChanges.contains(.paneHandedToClosing(sharedFixture.pane2))
            )
            check(
                "windows: closing a shared view stays sound",
                sharedFixture.scene.invariantViolations().isEmpty
            )
        } catch {
            check("windows: close fixture built", false)
        }
    }

    private static func stageChecks(_ check: (String, Bool) -> Void) {
        do {
            var fixture = try Self.fixture()
            let offStage = try fixture.scene.setOffStage(true, for: fixture.w1)
            check(
                "windows: Stage Manager can move a window off stage",
                offStage == [.windowStageChanged(fixture.w1, .offStage)]
                    && fixture.scene.offStageWindows == [fixture.w1]
            )
            check(
                "windows: off stage keeps the program running",
                fixture.scene.pane(fixture.pane1) != nil
                    && fixture.scene.invariantViolations().isEmpty
            )
            check(
                "windows: an off-stage window is not in the hidden list",
                fixture.scene.hiddenWindows.isEmpty
            )
            _ = try fixture.scene.hideWindow(fixture.w1)
            check(
                "windows: Stage Manager cannot unhide a user-hidden window",
                (try fixture.scene.setOffStage(false, for: fixture.w1)).isEmpty
                    && fixture.scene.window(fixture.w1)?.visibility == .hidden
            )

            let full = try fixture.scene.setFullScreen(true, for: fixture.w1)
            check(
                "windows: full screen is reported",
                full == [.windowFullScreenChanged(fixture.w1, true)]
                    && fixture.scene.window(fixture.w1)?.isFullScreen == true
            )
            let restored = try fixture.scene.setFullScreen(false, for: fixture.w1)
            check(
                "windows: full screen never releases a program",
                fixture.scene.pane(fixture.pane1) != nil
                    && restored == [.windowFullScreenChanged(fixture.w1, false)]
            )
            check("windows: full screen stays sound", fixture.scene.invariantViolations().isEmpty)
        } catch {
            check("windows: stage fixture built", false)
        }
    }

    private static func menuChecks(_ check: (String, Bool) -> Void) {
        do {
            var fixture = try Self.fixture()
            _ = try fixture.scene.hideWindow(fixture.w2)
            _ = try fixture.scene.setFullScreen(true, for: fixture.w2)
            _ = try fixture.scene.hideWindow(fixture.w1)
            check(
                "windows: the hidden list follows menu order",
                fixture.scene.hiddenWindows.map(\.id) == [fixture.w1, fixture.w2]
            )
            check(
                "windows: the hidden list carries titles and full screen",
                fixture.scene.hiddenWindows.last
                    == HiddenWindowEntry(id: fixture.w2, title: "Editor", isFullScreen: true)
            )
            _ = try fixture.scene.showWindow(fixture.w1)
            check(
                "windows: showing one hidden window leaves the rest",
                fixture.scene.hiddenWindows.map(\.id) == [fixture.w2]
            )
        } catch {
            check("windows: menu fixture built", false)
        }
    }

    private static func workspaceChecks(_ check: (String, Bool) -> Void) {
        var workspace = TabWorkspace()
        let firstWindow = workspace.addWindow()
        let secondWindow = workspace.addWindow()
        let sharedContent = UUID()
        let otherContent = UUID()

        guard let sharedTab = workspace.newTab(
            in: firstWindow,
            content: sharedContent,
            title: TabTitle(explicitName: "Build")
        ),
            workspace.newTab(
                in: secondWindow,
                content: otherContent,
                title: TabTitle(explicitName: "Editor")
            ) != nil,
            workspace.newTab(
                in: secondWindow,
                content: sharedContent,
                title: TabTitle(explicitName: "Build")
            ) != nil
        else {
            check("windows: tab workspace fixture built", false)
            return
        }

        var scene = WindowScene(workspace: workspace)
        check(
            "windows: adopting a TabWorkspace keeps window order",
            scene.menuOrder.map(\.rawValue) == [firstWindow, secondWindow]
        )
        check(
            "windows: the same content becomes one shared tab",
            scene.windowsShowing(sharedTab).map(\.rawValue) == [firstWindow, secondWindow]
        )
        check(
            "windows: adopting a TabWorkspace keeps the selected content",
            scene.window(WindowID(secondWindow))?.selectedTabID == sharedTab
        )

        _ = try? scene.hideWindow(WindowID(firstWindow))
        check(
            "windows: hiding an adopted window keeps its shared tab",
            scene.hiddenWindows.map(\.title) == ["Build"]
                && scene.windowsShowing(sharedTab).count == 2
        )

        let projected = scene.tabWorkspace()
        check(
            "windows: projecting back keeps both windows",
            projected.windows.map(\.id) == [firstWindow, secondWindow]
        )
        check(
            "windows: shared content stays shared across windows",
            projected.windows.flatMap(\.tabs).filter { $0.content == sharedContent }.count == 2
        )
        check(
            "windows: the round trip keeps titles and selection",
            projected.windows.flatMap(\.tabs).contains {
                $0.content == sharedContent && $0.title.display == "Build"
            }
                && projected.window(secondWindow)?.selectedTab?.content == sharedContent
        )
        check("windows: the projected workspace is sound", scene.invariantViolations().isEmpty)
    }

    private static func appKitChecks(_ check: (String, Bool) -> Void) {
        let window = AppWindow.make(version: "9.9.9")
        check(
            "windows: app windows can enter full screen",
            window.collectionBehavior.contains(.fullScreenPrimary)
        )
        check("windows: app windows survive close", !window.isReleasedWhenClosed)

        var hid = false
        let hide = WindowHideDelegate()
        hide.onHide = { _ in hid = true }
        window.makeKeyAndOrderFront(nil)
        check("windows: the red button hides instead of closing", !hide.windowShouldClose(window))
        check("windows: hiding leaves the window alive", hid && !window.isVisible)

        let menu = NSMenu(title: "Window")
        let controller = WindowMenuController(menu: menu)
        let first = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 120),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let second = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 120),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        first.title = "Build"
        second.title = "Editor"
        controller.register(first)
        controller.register(second)
        first.makeKeyAndOrderFront(nil)
        second.makeKeyAndOrderFront(nil)
        first.orderOut(nil)
        controller.refresh()
        let hidden = menu.items.first { $0.title == "Hidden Windows" }
        check(
            "windows: the Window menu lists hidden windows",
            hidden?.submenu?.items.map(\.title) == ["Build"]
        )
        controller.reveal(first)
        check(
            "windows: the menu brings a hidden window back",
            first.isVisible && controller.hiddenWindows.isEmpty
        )

        let delegate = AppDelegate()
        check(
            "windows: hiding the last window does not quit the app",
            !delegate.applicationShouldTerminateAfterLastWindowClosed(NSApp)
        )

        let appMenu = MainMenuBuilder.make(appName: "daVinci")
        let viewMenu = appMenu.items.first { $0.submenu?.title == "View" }?.submenu
        let fullScreen = viewMenu?.items.first {
            $0.identifier?.rawValue == ShortcutAction.toggleFullScreen.rawValue
        }
        check(
            "windows: the View menu offers full screen",
            fullScreen?.keyEquivalent == "f"
                && fullScreen?.keyEquivalentModifierMask == [.command, .control]
        )
    }

    /// The live-window checks that do not need Accessibility: AppKit keeps the
    /// standard buttons, the material sits behind the split tree, and the top
    /// row follows the buttons' measured frame.
    private static func windowChromeChecks(_ check: (String, Bool) -> Void) {
        let window = AppWindow.make(version: "9.9.9")
        check("windows: the window is not opaque", !window.isOpaque)
        check(
            "windows: the window background is clear so the material sees the desktop",
            window.backgroundColor == .clear
        )
        var surface: NSColor?
        window.effectiveAppearance.performAsCurrentDrawingAppearance {
            surface = DesignTokens.Surface.window.usingColorSpace(.sRGB)
        }
        check(
            "windows: the Surface.window base is opaque in its own colour",
            surface != nil
                && abs(surface!.alphaComponent - DesignTokens.Surface.windowAlpha) < 0.01
                && abs(surface!.alphaComponent - 1) < 0.01
        )

        let leading = WorkspaceID(high: 0, low: 1)
        var layout = SplitLayout(pane: leading)
        let right = WorkspaceID(high: 0, low: 2)
        _ = try? layout.split(
            leading,
            direction: .right,
            newPane: right,
            splitID: WorkspaceID(high: 0, low: 101)
        )
        let workspace = SplitWorkspaceView(
            frame: NSRect(x: 0, y: 0, width: 1000, height: 600),
            splitLayout: layout
        )
        workspace.cardStyle = .standard
        workspace.headerProvider = { _ in WorkspacePaneHeader(title: "zsh", subtitle: "~") }
        for pane in layout.paneIDs {
            workspace.setContentView(NSView(), for: pane)
        }
        let baseMaterial = workspace.windowBaseMaterialForCheck
        check(
            "windows: the window base is a full blur under an opaque base tint",
            baseMaterial.material == .headerView
                && baseMaterial.blendingMode == .behindWindow
                && baseMaterial.state == .active
                && abs(baseMaterial.alphaValue - 1) < 0.01
                && abs(workspace.windowBaseTintAlphaForCheck - WorkspaceChrome.current.windowBaseAlpha) < 0.01
        )
        window.setContentSize(NSSize(width: 1000, height: 600))
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.contentView = workspace
        window.orderFront(nil)
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))

        let chrome = WindowChrome(window: window)
        workspace.windowButtonsFrame = chrome.buttonsFrame(in: workspace)
        workspace.layoutSubtreeIfNeeded()
        window.layoutIfNeeded()

        let content = window.contentView
        let kinds = [
            NSWindow.ButtonType.closeButton,
            .miniaturizeButton,
            .zoomButton,
        ]
        let buttons = kinds.compactMap { window.standardWindowButton($0) }
        check(
            "windows: the standard buttons stay in AppKit's title bar",
            buttons.count == 3 && buttons.allSatisfy { button in
                var view: NSView? = button.superview
                while let current = view {
                    if current === content || (content.map { current.isDescendant(of: $0) } ?? false) {
                        return false
                    }
                    view = current.superview
                }
                return true
            }
        )

        let buttonsFrame = chrome.buttonsFrame(in: workspace)
        let style = WorkspacePaneCardStyle.standard
        let topCard = workspace.paneCard(leading)
        let leftFrame = topCard.map { $0.convert($0.bounds, to: workspace) }
        let titleFrame = topCard.map { $0.convert($0.headerTitleFrame, to: workspace) }
        let markFrame = topCard.map { $0.convert($0.headerMarkFrame, to: workspace) }
        let controlFrames = topCard.map { card in
            card.headerControlFrames.map { card.convert($0, to: workspace) }
        }
        if let leftFrame {
            check(
                "windows: the first card keeps the one window gap",
                abs(leftFrame.minX - style.outerInset) <= 0.5
                    && abs(leftFrame.minY - style.topInset) <= 0.5
            )
        } else {
            check("windows: the first card keeps the one window gap", false)
        }
        if let buttonsFrame, let leftFrame, let titleFrame, let markFrame, let controlFrames,
           let topCard {
            check(
                "windows: the window buttons sit inside the first pane",
                buttonsFrame.minX >= leftFrame.minX
                    && buttonsFrame.minY >= leftFrame.minY
                    && buttonsFrame.maxX <= leftFrame.maxX
                    && buttonsFrame.maxY <= leftFrame.maxY
            )
            let headerHeight = (buttonsFrame.midY - leftFrame.minY) * 2
            check(
                "windows: the header row shares the window buttons' centre",
                abs(titleFrame.midY - buttonsFrame.midY) <= 0.5
                    && controlFrames.allSatisfy { abs($0.midY - buttonsFrame.midY) <= 0.5 }
                    && abs(topCard.headerFrame.height - headerHeight) <= 0.5
            )
            let leadingFrame = markFrame.isEmpty ? titleFrame : markFrame
            check(
                "windows: the first title starts after the window buttons",
                leadingFrame.minX >= buttonsFrame.maxX + DesignTokens.Space.windowButtonClearance - 0.5
            )
            let content = [titleFrame, markFrame] + controlFrames
            check(
                "windows: no header content sits under a window button",
                content.allSatisfy { frame in
                    let overlap = frame.intersection(buttonsFrame)
                    return overlap.isNull || overlap.width <= 0.01 || overlap.height <= 0.01
                }
            )
        } else {
            check("windows: the window buttons sit inside the first pane", false)
            check("windows: the header row shares the window buttons' centre", false)
            check("windows: the first title starts after the window buttons", false)
            check("windows: no header content sits under a window button", false)
        }
        let rightCard = workspace.paneCard(right)
        let rightTitleFrame = rightCard.map { $0.convert($0.headerTitleFrame, to: workspace) }
        if let rightTitleFrame, let titleFrame, let rightCard, let topCard {
            check(
                "windows: every header has the same geometry",
                abs(rightTitleFrame.midY - titleFrame.midY) <= 0.5
                    && abs(rightCard.headerFrame.height - topCard.headerFrame.height) <= 0.5
            )
        } else {
            check("windows: every header has the same geometry", false)
        }

        let material = workspace.subviews.compactMap { $0 as? NSVisualEffectView }.first {
            $0.material == DesignTokens.Glass.windowSurfaceMaterial
                && $0.blendingMode == .behindWindow
                && $0.state == .active
        }
        check("windows: the window base is the active behind-window material", material != nil)

        let hide = WindowHideDelegate()
        let options = hide.window(
            window,
            willUseFullScreenPresentationOptions: [.fullScreen, .autoHideMenuBar]
        )
        check(
            "windows: full screen hides the menu bar and toolbar",
            options.isSuperset(of: [.fullScreen, .autoHideMenuBar, .autoHideToolbar])
        )

        check(
            "windows: double-click follows the title-bar preference",
            TitleBarDoubleClickAction(preference: "Maximize") == .zoom
                && TitleBarDoubleClickAction(preference: nil) == .zoom
                && TitleBarDoubleClickAction(preference: "Minimize") == .minimize
                && TitleBarDoubleClickAction(preference: "None") == .none
                && TitleBarDoubleClickAction(preference: "Something") == .zoom
        )

        let named = AppWindow.make(version: "9.9.9", title: "orion")
        check(
            "windows: the title is the session name, never the version",
            window.title.isEmpty && named.title == "orion"
                && !window.title.contains("9.9.9") && !named.title.contains("9.9.9")
        )
        named.close()

        window.orderOut(nil)
        window.contentView = nil
        window.close()
    }

    private static func errorChecks(_ check: (String, Bool) -> Void) {
        var scene = WindowScene()
        let unknownWindow = WindowID()
        let unknownTab = TabID()
        let unknownPane = PaneID()

        check(
            "windows: hiding an unknown window fails",
            sceneError { try scene.hideWindow(unknownWindow) } == .unknownWindow(unknownWindow)
        )
        check(
            "windows: closing an unknown window fails",
            sceneError { try scene.closeWindow(unknownWindow) } == .unknownWindow(unknownWindow)
        )
        check(
            "windows: creating a tab in an unknown window fails",
            sceneError { try scene.createTab(in: unknownWindow, title: "x") } == .unknownWindow(unknownWindow)
        )
        check(
            "windows: adding a pane to an unknown tab fails",
            sceneError { try scene.addPane(to: unknownTab, title: "x") } == .unknownTab(unknownTab)
        )
        check(
            "windows: moving an unknown pane fails",
            sceneError { try scene.movePane(unknownPane, toTab: unknownTab) } == .unknownPane(unknownPane)
        )

        let window = scene.createWindow(title: "Build")
        let tab = (try? scene.createTabWithPane(in: window, tabTitle: "shell", paneTitle: "zsh"))?.tab
        guard let tab else {
            check("windows: error fixture built", false)
            return
        }
        check(
            "windows: moving to an unknown tab fails",
            sceneError { try scene.movePane(unknownPane, toTab: tab) } == .unknownPane(unknownPane)
        )
        check(
            "windows: attaching an unknown tab fails",
            sceneError { try scene.attachTab(unknownTab, to: window) } == .unknownTab(unknownTab)
        )
        let missingWindow = WindowID()
        check(
            "windows: detaching from an unknown window fails",
            sceneError { try scene.detachTab(tab, from: missingWindow) } == .unknownWindow(missingWindow)
        )

        let empty = scene.createWindow(title: "Empty")
        let emptyTab = (try? scene.createTab(in: empty, title: "empty")) ?? TabID()
        check(
            "windows: an empty tab is detected before a pane exists",
            scene.invariantViolations().contains { $0.contains("has no panes") }
        )
        _ = try? scene.addPane(to: emptyTab, title: "shell")
        check(
            "windows: adding a pane clears the empty-tab violation",
            scene.invariantViolations().isEmpty
        )
    }

    private static func sceneError<T>(_ body: () throws -> T) -> WindowSceneError? {
        do {
            _ = try body()
            return nil
        } catch let error as WindowSceneError {
            return error
        } catch {
            return nil
        }
    }

    private static func strandedError<T>(_ body: () throws -> T) -> WindowSceneError? {
        sceneError(body)
    }
}
