import AppKit
import CoreGraphics
@testable import DaVinciKit
@testable import Workspace

/// Full screen keeps every pane card's layout the same as windowed mode: the
/// header row sits at the top of its card and the terminal body fills the rest
/// of the card below it. This is the regression for #701, where AppKit's
/// detached full-screen title bar moved the standard window buttons and a
/// measurement taken there made the header row fill (and centre in) the card.
@MainActor
enum FullScreenPaneLayoutChecks {
    private enum Appearance: CaseIterable {
        case light, dark

        var name: String { self == .light ? "light" : "dark" }

        var appearance: NSAppearance {
            NSAppearance(named: self == .dark ? .darkAqua : .aqua)!
        }
    }

    static func run(_ check: (String, Bool) -> Void) {
        WorkspaceChrome.installDesignTokens()
        let savedReduceTransparency = WorkspaceMotion.reduceTransparencyOverride
        let savedIncreaseContrast = WorkspaceMotion.increaseContrastOverride
        let savedReduceMotion = WorkspaceMotion.reduceMotionOverride
        // Exercise real Glass and Paper in both appearances, not the
        // accessibility overrides a machine may have turned on.
        WorkspaceMotion.reduceTransparencyOverride = false
        WorkspaceMotion.increaseContrastOverride = false
        WorkspaceMotion.reduceMotionOverride = true
        defer {
            WorkspaceMotion.reduceTransparencyOverride = savedReduceTransparency
            WorkspaceMotion.increaseContrastOverride = savedIncreaseContrast
            WorkspaceMotion.reduceMotionOverride = savedReduceMotion
        }

        guard let screen = NSScreen.main else {
            print("skip: fullscreen layout: no screen to enter full screen on")
            return
        }

        // The test binary has never finished launching, so AppKit will not
        // make its window key or run the full-screen transition.
        if !NSApp.isRunning {
            NSApp.finishLaunching()
        }
        let previousPolicy = NSApp.activationPolicy()
        NSApp.setActivationPolicy(.regular)
        defer { NSApp.setActivationPolicy(previousPolicy) }

        let topLeft = WorkspaceID(high: 0, low: 61)
        let topRight = WorkspaceID(high: 0, low: 62)
        let bottom = WorkspaceID(high: 0, low: 63)
        let rootSplit = WorkspaceID(high: 0, low: 111)
        let topSplit = WorkspaceID(high: 0, low: 112)
        var layout = SplitLayout(pane: topLeft)
        guard (try? layout.split(
            topLeft,
            direction: .down,
            newPane: bottom,
            splitID: rootSplit
        )) != nil,
            (try? layout.split(
                topLeft,
                direction: .right,
                newPane: topRight,
                splitID: topSplit
            )) != nil
        else {
            check("fullscreen layout: the three-pane layout builds", false)
            return
        }
        _ = try? layout.setRatio(rootSplit, ratio: 0.5)
        _ = try? layout.setRatio(topSplit, ratio: 0.5)
        try? layout.focus(topLeft)

        let contentSize = NSSize(width: 1000, height: 600)
        let window = AppWindow.make(version: "test")
        window.setContentSize(contentSize)
        let container = NSView(frame: NSRect(origin: .zero, size: contentSize))
        container.autoresizingMask = [.width, .height]
        window.contentView = container

        let workspace = SplitWorkspaceView(
            frame: NSRect(origin: .zero, size: contentSize),
            splitLayout: layout
        )
        workspace.autoresizingMask = [.width, .height]
        workspace.cardStyle = .standard
        workspace.minimumPaneWidth = DesignTokens.Size.paneMinimumWidth
        workspace.minimumPaneHeight = DesignTokens.Height.paneMinimumHeight
        workspace.paneBackgroundColor = DesignTokens.Surface.pane
        workspace.dimsInactivePanes = true
        workspace.paneMaterial = .glass
        workspace.paneGap = DesignTokens.Space.paneGap
        workspace.headerProvider = { pane in
            switch pane {
            case topLeft: return WorkspacePaneHeader(title: "one", subtitle: "~")
            case topRight: return WorkspacePaneHeader(title: "two", subtitle: "~/src")
            default: return WorkspacePaneHeader(title: "three", subtitle: "~/src/work")
            }
        }
        var bodies: [WorkspaceID: NSView] = [:]
        for pane in layout.paneIDs {
            let body = NSView()
            body.wantsLayer = true
            body.layer?.backgroundColor = NSColor.clear.cgColor
            bodies[pane] = body
            workspace.setContentView(body, for: pane)
        }

        // WindowChrome is created before the workspace joins the window, as
        // it is in the app: the chrome observes the full-screen notification
        // first, so a detached title-bar measurement arrives before the
        // workspace knows the window entered full screen.
        let chrome = WindowChrome(window: window)
        chrome.onChange = { [weak chrome, weak workspace] in
            guard let chrome, let workspace else { return }
            workspace.windowButtonsFrame = chrome.buttonsFrame(in: workspace)
        }
        container.addSubview(workspace)
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        _ = wait(3, until: { window.isVisible && NSApp.isActive && window.isKeyWindow })
        pump(0.2)
        window.layoutIfNeeded()
        workspace.layoutSubtreeIfNeeded()
        workspace.windowButtonsFrame = chrome.buttonsFrame(in: workspace)
        workspace.layoutSubtreeIfNeeded()

        let style = WorkspacePaneCardStyle.standard
        let measuredButtons = chrome.buttonsFrame(in: workspace)
        let expectedHeaderHeight = measuredButtons.map { ($0.midY - style.topInset) * 2 }
            ?? DesignTokens.Height.paneHeader

        func apply(_ appearance: Appearance, _ material: Workspace.PaneMaterial) {
            let nsAppearance = appearance.appearance
            window.appearance = nsAppearance
            workspace.appearance = nsAppearance
            workspace.paneMaterial = material
            window.layoutIfNeeded()
            workspace.layoutSubtreeIfNeeded()
        }

        func verify(_ phase: String) {
            for appearance in Appearance.allCases {
                for material in [Workspace.PaneMaterial.glass, .paper] {
                    apply(appearance, material)
                    let materialName = material == .paper ? "Paper" : "Glass"
                    let problems = layoutProblems(
                        workspace: workspace,
                        panes: layout.paneIDs,
                        bodies: bodies,
                        expectedHeaderHeight: expectedHeaderHeight,
                        phase: "\(phase) \(materialName) \(appearance.name)"
                    )
                    for problem in problems {
                        print("fullscreen layout: \(problem)")
                    }
                    check(
                        "fullscreen layout: \(phase) \(materialName) \(appearance.name) keeps headers at the top and bodies filling the cards",
                        problems.isEmpty
                    )
                }
            }
        }

        verify("windowed")

        let savedPointer = CGEvent(source: nil)?.location ?? .zero
        window.toggleFullScreen(nil)
        if wait(8, until: { window.styleMask.contains(.fullScreen) }) {
            _ = wait(3, until: { workspace.bounds.height > contentSize.height + 1 })
            pump(0.3)
            window.layoutIfNeeded()
            workspace.layoutSubtreeIfNeeded()
            verify("full screen")

            // A divider drag or another layout change in full screen resizes
            // the cards; the header and body must follow the card frame.
            workspace.previewDividerRatio(rootSplit, ratio: 0.45)
            workspace.previewDividerRatio(topSplit, ratio: 0.45)
            window.layoutIfNeeded()
            workspace.layoutSubtreeIfNeeded()
            verify("full screen resized")
            workspace.previewDividerRatio(rootSplit, ratio: 0.5)
            workspace.previewDividerRatio(topSplit, ratio: 0.5)
            window.layoutIfNeeded()
            workspace.layoutSubtreeIfNeeded()

            CGWarpMouseCursorPosition(savedPointer)
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            window.toggleFullScreen(nil)
            var exited = wait(8, until: { !window.styleMask.contains(.fullScreen) })
            if !exited {
                window.toggleFullScreen(nil)
                exited = wait(8, until: { !window.styleMask.contains(.fullScreen) })
            }
            pump(0.3)
            window.layoutIfNeeded()
            workspace.layoutSubtreeIfNeeded()
            check("fullscreen layout: the window leaves full screen", exited)
            if exited {
                let remeasured = wait(3, until: {
                    chrome.buttonsFrame(in: workspace) != nil
                        && workspace.windowButtonsFrame != nil
                })
                window.layoutIfNeeded()
                workspace.layoutSubtreeIfNeeded()
                check(
                    "fullscreen layout: the window buttons are measured again after leaving full screen",
                    remeasured
                )
                verify("windowed after full screen")
            }
        } else {
            print("skip: fullscreen layout: this session did not enter full screen; checking a screen-sized window with the toolbar hidden instead")
            window.toolbar?.isVisible = false
            window.setFrame(screen.frame, display: true)
            workspace.setFullScreenForCheck(true)
            window.layoutIfNeeded()
            workspace.layoutSubtreeIfNeeded()
            verify("full-screen window fallback")

            workspace.setFullScreenForCheck(false)
            window.toolbar?.isVisible = true
            window.setContentSize(contentSize)
            window.center()
            window.layoutIfNeeded()
            workspace.layoutSubtreeIfNeeded()
            verify("windowed after fallback")
        }

        window.orderOut(nil)
        window.close()
    }

    private static func layoutProblems(
        workspace: SplitWorkspaceView,
        panes: [WorkspaceID],
        bodies: [WorkspaceID: NSView],
        expectedHeaderHeight: CGFloat,
        phase: String
    ) -> [String] {
        var problems: [String] = []
        let style = WorkspacePaneCardStyle.standard
        for pane in panes {
            guard let card = workspace.paneCard(pane), let body = bodies[pane] else {
                problems.append("\(phase): pane \(pane.shortPrefix) has no card or body")
                continue
            }
            let cardBounds = card.bounds
            let cardFrame = card.convert(cardBounds, to: workspace)
            let header = card.headerFrameInCard
            let headerInWorkspace = card.convert(header, to: workspace)
            let bodyFrame = body.convert(body.bounds, to: card)
            let expectedBody = style.bodyRect(in: cardBounds.size)

            if abs(header.minY) > 0.5
                || abs(header.height - expectedHeaderHeight) > 0.5
                || abs(header.width - cardBounds.width) > 0.5 {
                problems.append(
                    "\(phase): pane \(pane.shortPrefix) header \(header) in card \(cardBounds.size), want top 0 and height \(expectedHeaderHeight)"
                )
            }
            if abs(headerInWorkspace.minY - cardFrame.minY) > 0.5 {
                problems.append(
                    "\(phase): pane \(pane.shortPrefix) header top \(headerInWorkspace.minY) is not at the card top \(cardFrame.minY)"
                )
            }
            if !cardBounds.insetBy(dx: -0.5, dy: -0.5).contains(header) {
                problems.append(
                    "\(phase): pane \(pane.shortPrefix) header \(header) is outside the card \(cardBounds)"
                )
            }
            if abs(bodyFrame.minX - expectedBody.minX) > 0.5
                || abs(bodyFrame.minY - expectedBody.minY) > 0.5
                || abs(bodyFrame.width - expectedBody.width) > 0.5
                || abs(bodyFrame.height - expectedBody.height) > 0.5 {
                problems.append(
                    "\(phase): pane \(pane.shortPrefix) body \(bodyFrame) does not fill the card below the header, want \(expectedBody)"
                )
            }
            if bodyFrame.minY < header.maxY - 0.5 {
                problems.append(
                    "\(phase): pane \(pane.shortPrefix) body \(bodyFrame) overlaps the header \(header)"
                )
            }
            if bodyFrame.width <= 0 || bodyFrame.height <= 0 {
                problems.append(
                    "\(phase): pane \(pane.shortPrefix) body is not visible: \(bodyFrame)"
                )
            }
            if !cardBounds.insetBy(dx: -0.5, dy: -0.5).contains(bodyFrame) {
                problems.append(
                    "\(phase): pane \(pane.shortPrefix) body \(bodyFrame) is outside the card \(cardBounds)"
                )
            }
            if body.superview == nil || body.isHidden {
                problems.append(
                    "\(phase): pane \(pane.shortPrefix) body is detached or hidden"
                )
            }
            if !workspace.bounds.insetBy(dx: -0.5, dy: -0.5).contains(cardFrame) {
                problems.append(
                    "\(phase): pane \(pane.shortPrefix) card \(cardFrame) is outside the workspace \(workspace.bounds)"
                )
            }
        }
        return problems
    }

    /// Service AppKit's queue so the full-screen transition advances.
    private static func pump(_ seconds: TimeInterval) {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if let event = NSApp.nextEvent(
                matching: .any,
                until: Date().addingTimeInterval(0.05),
                inMode: .default,
                dequeue: true
            ) {
                NSApp.sendEvent(event)
            }
        }
    }

    @discardableResult
    private static func wait(_ seconds: TimeInterval, until condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            pump(0.05)
        }
        return condition()
    }
}
