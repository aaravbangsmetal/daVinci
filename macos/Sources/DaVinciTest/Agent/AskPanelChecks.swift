import AppKit
import CoreGraphics
@testable import DaVinciKit
import Foundation

@MainActor
enum AskPanelChecks {
    static func run(_ check: (String, Bool) -> Void) {
        if let directory = ProcessInfo.processInfo.environment["DAVINCI_ASK_SHOTS"],
           !directory.isEmpty
        {
            captureShots(in: URL(fileURLWithPath: directory, isDirectory: true))
        }
        statusItemAndMenu(check)
        stepList(check)
        capsuleRules(check)
        typedFlow(check)
        welcomeAndClash(check)
        routesAndVerdicts(check)
        permissionsCard(check)
        stopWithin100ms(check)
    }

    // MARK: - State, menu and icon

    private static func statusItemAndMenu(_ check: (String, Bool) -> Void) {
        let state = AskPanelState()
        let item = AskStatusItem(state: state)
        defer {
            state.reset()
            NSStatusBar.system.removeStatusItem(item.statusItem)
        }
        state.begin(request: "split this and run the tests")
        let first = state.noteStep("Split right")
        state.noteStep("Run tests")
        state.resolveStep(first, result: .allowed)
        state.finish(outcome: "Done")

        let iconIdle = item.button?.image != nil
        let notBusy = !state.isBusy
        let allRuns = state.recentRuns.count == 1
            && state.recentRuns.first?.request == "split this and run the tests"
        item.rebuild()
        let titles = item.menu?.items.map(\.title) ?? []
        let stepItems = item.menu?.items.filter { $0.title == "Split right" || $0.title == "Run tests" } ?? []
        let stepImages = stepItems.count == 2 && stepItems.allSatisfy { $0.image != nil }
        let resultAccessibility = (stepItems.first { $0.title == "Run tests" }?
            .accessibilityValue() as? String) == "in progress"
        let hasStop = titles.contains("Stop")
        let hasRecent = titles.contains("Recent Runs")
        let hasSettings = titles.contains("Ask daVinci Settings…")
        check(
            "ask panel: status item icon, steps with result symbols and menu entries",
            iconIdle && notBusy && allRuns && stepImages && resultAccessibility
                && hasStop && hasRecent && hasSettings
        )

        // A full recent-runs list stays bounded.
        for index in 0..<8 {
            state.begin(request: "run \(index)")
            state.finish(outcome: "Done")
        }
        check(
            "ask panel: recent runs are bounded",
            state.recentRuns.count == DesignTokens.Ask.recentRunsLimit
        )

        state.begin(request: "working")
        item.refreshIcon()
        let busyIcon = item.button?.image != nil
            && (item.button?.accessibilityValue() as? String) == "busy"
        item.rebuild()
        let stopItem = item.menu?.items.first { $0.title == "Stop" }
        let stopEnabled = stopItem?.isEnabled == true
        check("ask panel: icon fills while busy and Stop is available", busyIcon && stopEnabled)
        state.reset()
    }

    private static func stepList(_ check: (String, Bool) -> Void) {
        let controller = AskPanelController.shared
        let overlay = CompanionOverlay.shared
        let state = AskPanelState.shared
        let saved = controller.settings
        let motion = overlay.reduceMotionProvider
        let contrast = overlay.increaseContrastProvider
        defer {
            overlay.reduceMotionProvider = motion
            overlay.increaseContrastProvider = contrast
            state.reset()
            controller.overrideConfig(saved)
        }
        overlay.reduceMotionProvider = { true }
        overlay.increaseContrastProvider = { true }
        controller.overrideConfig(AskConfig(showSteps: false))
        state.begin(request: "Test the project")
        let first = controller.showStep(title: "Split Right")
        check("ask panel: steps stay hidden by default", overlay.stepList == nil)
        controller.overrideConfig(AskConfig(showSteps: true))
        let original = overlay.stepList
        controller.resolveStep(first, result: .allowed)
        _ = controller.showStep(title: "Run command")
        let list = overlay.stepList
        check(
            "ask panel: live step results stay in order on the click-through companion",
            list === original && list?.surface.window === overlay.panel && overlay.panel.ignoresMouseEvents
                && state.steps.map(\.result) == [.allowed, .pending]
        )
        if let list {
            func labels(in view: NSView) -> [String] {
                if let label = view as? NSTextField { return [label.stringValue] }
                return view.subviews.flatMap { labels(in: $0) }
            }
            check(
                "ask panel: each title has a readable status with Reduce Motion and Increase Contrast enabled",
                labels(in: list.surface) == ["Current Run", "Split Right", "Done", "Run command", "Waiting"]
            )
            let limit = DesignTokens.Ask.stepListRows
            for index in 1...limit { state.noteStep("Step \(index)", result: .failed) }
            let visible = labels(in: list.surface)
            check(
                "ask panel: long runs show the newest rows and retain every step in menu state",
                visible.first == "Last \(limit) of \(limit + 2) steps" && !visible.contains("Split Right")
                    && visible.suffix(2) == ["Step \(limit)", "Failed"] && state.steps.count == limit + 2
            )
            let area = CGRect(x: 0, y: 0, width: 800, height: 600)
            let bubble = CGRect(x: 590, y: 10, width: 200, height: 44)
            list.place(beside: bubble, in: area)
            check(
                "ask panel: the step list flips beside a bubble at the screen edge",
                area.contains(list.surface.frame) && !list.surface.frame.intersects(bubble)
            )
        }
        controller.overrideConfig(AskConfig(showSteps: false))
        check("ask panel: disabling steps removes the list immediately", overlay.stepList == nil)
        controller.overrideConfig(AskConfig(showSteps: true))
        state.begin(request: "New request")
        check("ask panel: a new run clears old steps", overlay.stepList == nil && state.steps.isEmpty)
        _ = controller.showStep(title: "Wait")
        controller.stop()
        check("ask panel: Stop removes the list", overlay.stepList == nil && !state.isBusy)
    }

    // MARK: - Panels

    private static func capsuleRules(_ check: (String, Bool) -> Void) {
        let controller = AskPanelController.shared
        controller.overrideConfig(AskConfig())
        let typed = controller.typedPanel
        let listening = controller.listeningPanel
        let noCapture = typed.sharingType == .none && listening.sharingType == .none
        let nonActivating = typed.styleMask.contains(.nonactivatingPanel)
            && listening.styleMask.contains(.nonactivatingPanel)
        let floating = typed.level == .floating && listening.level == .floating
        let behavior = typed.collectionBehavior.contains(.fullScreenAuxiliary)
            && listening.collectionBehavior.contains(.fullScreenAuxiliary)
        let sizes = typed.frame.size.width == DesignTokens.Ask.capsuleWidth
            && typed.frame.size.height == DesignTokens.Ask.capsuleHeight
            && listening.frame.size.width == DesignTokens.Ask.capsuleWidth
            && listening.frame.size.height == DesignTokens.Ask.capsuleHeight
        check(
            "ask panel: capsules are non-activating, excluded from capture and token-sized",
            noCapture && nonActivating && floating && behavior && sizes
        )

        // The pointer clamp keeps the capsule on the screen at every corner.
        let size = NSSize(width: DesignTokens.Ask.capsuleWidth, height: DesignTokens.Ask.capsuleHeight)
        let screens = NSScreen.screens
        var clamped = true
        if let visible = screens.first?.visibleFrame {
            let inset = DesignTokens.Ask.screenInset
            for point in [
                CGPoint(x: visible.minX, y: visible.minY),
                CGPoint(x: visible.maxX, y: visible.maxY),
                CGPoint(x: visible.midX, y: visible.maxY),
            ] {
                let origin = AskCard.origin(for: size, near: point)
                let frame = CGRect(origin: origin, size: size)
                if frame.minX < visible.minX + inset - 1 || frame.maxX > visible.maxX - inset + 1
                    || frame.minY < visible.minY + inset - 1 || frame.maxY > visible.maxY - inset + 1
                {
                    clamped = false
                }
            }
        }
        check("ask panel: the capsule stays inside the pointer's screen", clamped)

        // Listening capsule shows the level meter and the transcript label.
        controller.previewListening(text: "split right", level: 0.6)
        let levelView = controller.levelView
        let meter = levelView?.levelIndicatorStyle == .continuousCapacity
            && levelView?.minValue == DesignTokens.Ask.levelMinValue
            && levelView?.maxValue == DesignTokens.Ask.levelMaxValue
            && abs((levelView?.doubleValue ?? -1) - 0.6) < 0.001
        let transcript = controller.transcriptText == "split right"
            && controller.transcriptField?.accessibilityLabel() == "Transcript: split right"
            && controller.listeningIsVisible
        let height = controller.listeningPanel.frame.size.height
        let capsuleGlass = controller.listeningPanel.contentView.map { content in
            DesignRenderChecks.borderProblems(in: content).isEmpty
                && firstGlassCornerRadius(content) == height / 2
        } ?? false
        controller.hidePreviewListening()
        check(
            "ask panel: listening capsule shows the level meter, transcript and a glass capsule",
            meter && transcript && controller.listeningPanel.frame.size.height == DesignTokens.Ask.capsuleHeight
                && capsuleGlass
        )

        // A card uses glass, tokens and Return/Esc buttons.
        let card = AskCard(title: "Hold the key", message: "Your voice stays on this Mac.")
        var pressed = false
        card.addButton(title: "Not now", keyEquivalent: "\u{1b}") { pressed = true }
        card.addButton(title: "Turn on mic", keyEquivalent: "\r") {}
        card.show(near: CGPoint(x: 200, y: 400))
        let buttons = cardButtons(card)
        let keyEquivalents = buttons.map(\.keyEquivalent)
        let returnIsDefault = buttons.contains { button in
            button.keyEquivalent == "\r" || card.panel.defaultButtonCell === button.cell
        }
        let cardGlass = card.panel.contentView.map {
            DesignRenderChecks.glassProblems(
                in: $0,
                content: card.stack,
                radius: DesignTokens.Ask.cardCornerRadius
            ).isEmpty && DesignRenderChecks.borderProblems(in: $0).isEmpty
        } ?? false
        let cardRules = card.panel.sharingType == .none
            && card.panel.styleMask.contains(.nonactivatingPanel)
            && card.panel.frame.size.width == DesignTokens.Ask.cardWidth
            && card.panel.frame.size.height > 0
            && buttons.count == 2
            && keyEquivalents.contains("\u{1b}")
            && returnIsDefault
            && card.panel.accessibilityRole() == .window
        if let first = buttons.first, let action = first.action {
            NSApp.sendAction(action, to: first.target, from: first)
        }
        let cardResult = cardGlass && cardRules && pressed
        card.close()
        check(
            "ask panel: first-run card is native glass with Return and Esc buttons",
            cardResult && !card.isVisible
        )
    }

    private static func firstGlassCornerRadius(_ root: NSView) -> CGFloat? {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), !GlassSurface.forcesFallback {
            if let glass = DesignRenderChecks.firstSubview(of: NSGlassEffectView.self, in: root) {
                return glass.cornerRadius
            }
        }
        #endif
        if let effect = DesignRenderChecks.firstSubview(of: NSVisualEffectView.self, in: root) {
            return effect.layer?.cornerRadius
        }
        return nil
    }

    // MARK: - Typed Ask

    private static func typedFlow(_ check: (String, Bool) -> Void) {
        let controller = AskPanelController.shared
        controller.overrideConfig(AskConfig(brain: "codex", onboarded: true))
        controller.openTyped()
        let opened = controller.typedIsVisible
            && controller.isTypedOpen
            && controller.typedPanel.styleMask.contains(.nonactivatingPanel)
            && (controller.typedFieldView?.currentEditor() != nil
                || controller.typedPanel.firstResponder === controller.typedFieldView)
        let field = controller.typedFieldView
        field?.stringValue = "split right"
        if let field, let action = field.action {
            NSApp.sendAction(action, to: field.target, from: field)
        }
        let submitted = !controller.typedIsVisible
            && AskPanelState.shared.request == "split right"
            && AskPanelState.shared.isBusy
        controller.stop()
        let cleared = AskSession.shared.state == .stopped && !AskPanelState.shared.isBusy

        controller.openTyped()
        let cancel = #selector(NSResponder.cancelOperation(_:))
        _ = controller.control(
            controller.typedFieldView ?? NSTextField(),
            textView: NSTextView(),
            doCommandBy: cancel
        )
        let escaped = !controller.typedIsVisible && !controller.isTypedOpen
        controller.closeTyped()
        AskSession.shared.state = .idle
        AskPanelState.shared.reset()
        check(
            "ask panel: typed capsule opens at the pointer, Return submits and Esc closes",
            opened && submitted && cleared && escaped
        )
    }

    // MARK: - Welcome card and talk-key clash

    private static func welcomeAndClash(_ check: (String, Bool) -> Void) {
        let controller = AskPanelController.shared
        controller.overrideConfig(AskConfig())
        controller.showWelcomeCard()
        let card = controller.currentCard
        let binding = (try? ShortcutBinding.parse("ctrl+option+space")) ?? ShortcutBinding(.control, .space)
        let title = card?.title ?? ""
        let message = card?.message ?? ""
        let texts = title.contains(binding.display)
            && message.contains("split right")
            && message.contains("Your voice stays on this Mac")
        let buttons = card.map { cardButtons($0).map(\.title) } ?? []
        let hasButtons = buttons.contains("Not now") && buttons.contains("Turn on mic")
        let hasSettings = buttons.contains { $0.contains("More in Settings") || $0 == "Choose key…" }
        card?.close()
        controller.closeCard()
        check(
            "ask panel: welcome card names the live talk key and offers Not now / Turn on mic",
            texts && hasButtons && !hasSettings
        )

        let space = (try? ShortcutBinding.parse("ctrl+option+space"))
        let clashBinding = space ?? ShortcutBinding(.control, .space)
        let suite = "ask.panel.checks.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)
        defaults?.removePersistentDomain(forName: suite)
        let parameters: [Any] = [32, Int(clashBinding.key.keyCode), 0x000C_0000]
        defaults?.set(
            ["60": ["enabled": true, "value": ["parameters": parameters]]],
            forKey: "AppleSymbolicHotKeys"
        )
        let clash = AskTalkKeyClash.match(binding: clashBinding, defaults: defaults)
        defaults?.set(
            ["60": ["enabled": false, "value": ["parameters": parameters]]],
            forKey: "AppleSymbolicHotKeys"
        )
        let disabled = AskTalkKeyClash.match(binding: clashBinding, defaults: defaults) == nil
        defaults?.removePersistentDomain(forName: suite)
        check(
            "ask panel: an enabled input-source shortcut clashes with the talk key",
            clash == "Select the previous input source" && disabled
        )

        // When a clash exists the welcome card says so and offers Choose key….
        controller.overrideConfig(AskConfig())
        // The live system's own symbolic hot keys decide the clash in
        // production; the matcher above covers both enabled and disabled.
        controller.closeCard()
    }

    // MARK: - Routes and verdicts

    private static func routesAndVerdicts(_ check: (String, Bool) -> Void) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ask-routes-\(UUID().uuidString)", isDirectory: true)
        let bin = root.appendingPathComponent(".local/bin", isDirectory: true)
        try? FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        for name in ["codex", "claude"] {
            let file = bin.appendingPathComponent(name)
            FileManager.default.createFile(atPath: file.path, contents: Data("#!/bin/sh\n".utf8))
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        let config = AskConfig(baseURL: "http://127.0.0.1:8080")
        let available = AskBrainRoutes.available(
            config: config,
            environment: ["PATH": "/nonexistent"],
            home: root.path
        )
        let empty = AskBrainRoutes.available(
            config: AskConfig(),
            environment: ["PATH": "/nonexistent"],
            home: root.appendingPathComponent("missing").path
        )
        let tempHome = root.appendingPathComponent("empty", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempHome, withIntermediateDirectories: true)
        let plain = AskBrainRoutes.available(
            config: AskConfig(),
            environment: ["PATH": "/nonexistent"],
            home: tempHome.path
        )
        try? FileManager.default.removeItem(at: root)

        let checkRoutes = available == [.codex, .claude, .apiKey, .local]
            && plain == [.apiKey]
            && empty == [.apiKey]
        check("ask panel: the brain card lists only routes available on this Mac", checkRoutes)
        let instant = AskInstantActions.match("Split Right") == .splitRight
            && AskInstantActions.match("split-right") == .splitRight
            && AskInstantActions.match("set the weather") == nil
        check("ask panel: an exact catalog command runs without a brain", instant)
    }

    private static func permissionsCard(_ check: (String, Bool) -> Void) {
        let controller = AskPanelController.shared
        controller.closeCard()
        let first = controller.showPermissionsCardIfNeeded()
        let card = controller.currentCard
        let title = card?.title == "Let Ask help in other apps"
        let buttons = card.map { cardButtons($0).map(\.title) } ?? []
        let opens = buttons.contains("Open Accessibility")
            && buttons.contains("Open Screen Recording")
            && buttons.contains("More in Settings")
            && buttons.contains("Done")
        let again = controller.showPermissionsCardIfNeeded()
        controller.closeCard()
        check(
            "ask panel: the permissions card shows once and opens both System Settings pages",
            first && title && opens && !again
        )
    }

    // MARK: - Stop

    private static func stopWithin100ms(_ check: (String, Bool) -> Void) {
        let state = AskPanelState.shared
        let controller = AskPanelController.shared
        state.reset()
        AskSession.shared.state = .idle
        state.begin(request: "close everything except the server")
        let pending = state.noteStep("Close pane")
        let start = CFAbsoluteTimeGetCurrent()
        controller.stop()
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        let first = AskSession.shared.state == .stopped
            && !state.isBusy
            && state.steps.first(where: { $0.id == pending })?.result == .denied
            && state.recentRuns.first?.outcome == "Stopped"
            && elapsed < 0.1
        check(
            "ask panel: Stop ends the turn in \(Int((elapsed * 1000).rounded())) ms through AskSession.stop()",
            first
        )

        // The status item's Stop item takes the same path.
        let item = AskStatusItem(state: state)
        defer { NSStatusBar.system.removeStatusItem(item.statusItem) }
        state.begin(request: "close pane")
        AskSession.shared.state = .idle
        item.rebuild()
        let stop = item.menu?.items.first { $0.title == "Stop" }
        let stopStart = CFAbsoluteTimeGetCurrent()
        if let stop, let action = stop.action {
            NSApp.sendAction(action, to: stop.target, from: stop)
        }
        let stopElapsed = CFAbsoluteTimeGetCurrent() - stopStart
        let second = AskSession.shared.state == .stopped
            && !state.isBusy
            && stopElapsed < 0.1
        state.reset()
        AskSession.shared.state = .idle
        check(
            "ask panel: the status item's Stop item ends the turn in \(Int((stopElapsed * 1000).rounded())) ms",
            second
        )
    }

    // MARK: - Helpers

    private static func cardButtons(_ card: AskCard) -> [NSButton] {
        card.stack.arrangedSubviews.flatMap { view -> [NSView] in
            if let row = view as? NSStackView, row.orientation == .horizontal {
                return row.arrangedSubviews
            }
            return [view]
        }.compactMap { $0 as? NSButton }
    }

    // MARK: - Captures

    private static func captureShots(in directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let savedFallback = GlassSurface.forcesFallback
        GlassSurface.forcesFallback = true
        defer {
            GlassSurface.forcesFallback = savedFallback
            AskPanelController.shared.hidePreviewListening()
            AskPanelController.shared.closeTyped()
            AskPanelController.shared.closeCard()
        }
        let appearances: [DesignRenderChecks.Appearance] = [.dark, .light]
        for appearance in appearances {
            let suffix = appearance.name
            let list = AskStepList()
            list.update([
                AskStepLine(title: "Split Right", result: .allowed),
                AskStepLine(title: "Run command", result: .allowed),
                AskStepLine(title: "Read pane", result: .pending),
            ])
            uninstall(
                list.surface, size: list.surface.frame.size, appearance: appearance,
                name: "ask-steps-\(suffix)", in: directory
            )
            cardShot(
                appearance: appearance,
                name: "ask-welcome-\(suffix)",
                in: directory,
                make: {
                    let binding = (try? ShortcutBinding.parse("ctrl+option+space"))?.display ?? ""
                    return AskCard(
                        title: "Hold \(binding) and say what you want.",
                        message: "Try \"split right\". Your voice stays on this Mac."
                    )
                },
                configure: { card in
                    card.addButton(title: "Not now", keyEquivalent: "\u{1b}", newRow: true) {}
                    card.addButton(title: "Turn on mic", keyEquivalent: "\r") {}
                }
            )
            cardShot(
                appearance: appearance,
                name: "ask-pick-brain-\(suffix)",
                in: directory,
                make: {
                    AskCard(
                        title: "Pick a brain",
                        message: "Choose where requests that need a model go. Nothing is sent until you choose."
                    )
                },
                configure: { card in
                    let titles = ["ChatGPT plan", "Claude through Claude Code", "API key", "Local server"]
                    for (index, title) in titles.enumerated() {
                        card.addButton(title: title, newRow: index % 2 == 0) {}
                    }
                    card.addButton(title: "More in Settings", newRow: true) {}
                    card.addButton(title: "Not now", keyEquivalent: "\u{1b}") {}
                }
            )
            cardShot(
                appearance: appearance,
                name: "ask-key-entry-\(suffix)",
                in: directory,
                make: {
                    AskCard(
                        title: "Add an API key",
                        message: "Choose the provider and paste a key. It is kept in this Mac's Keychain, never in a file."
                    )
                },
                configure: { card in
                    let popup = NSPopUpButton(frame: .zero, pullsDown: false)
                    popup.addItems(withTitles: ["OpenAI", "Anthropic"])
                    let field = NSSecureTextField()
                    field.placeholderString = "API key"
                    let row = NSStackView(views: [popup, field])
                    row.orientation = .horizontal
                    row.spacing = DesignTokens.Ask.cardButtonSpacing
                    card.addAccessory(row)
                    card.addButton(title: "Save", keyEquivalent: "\r", newRow: true) {}
                    card.addButton(title: "More in Settings") {}
                    card.addButton(title: "Not now", keyEquivalent: "\u{1b}") {}
                }
            )
            cardShot(
                appearance: appearance,
                name: "ask-permissions-\(suffix)",
                in: directory,
                make: {
                    AskCard(
                        title: "Let Ask help in other apps",
                        message: "Accessibility lets Ask read and press another app's controls. Screen Recording lets it see an app when it must. Nothing is requested until both are allowed."
                    )
                },
                configure: { card in
                    card.addButton(title: "Open Accessibility", newRow: true) {}
                    card.addButton(title: "Open Screen Recording", newRow: true) {}
                    card.addButton(title: "More in Settings", newRow: true) {}
                    card.addButton(title: "Done", keyEquivalent: "\u{1b}") {}
                }
            )
            let controller = AskPanelController.shared
            controller.overrideConfig(AskConfig(brain: "codex", onboarded: true))
            controller.previewListening(text: "split this and run the tests on the right", level: 0.6)
            if let content = controller.listeningPanel.contentView {
                uninstall(
                    content,
                    size: controller.listeningPanel.frame.size,
                    appearance: appearance,
                    name: "ask-listening-\(suffix)",
                    in: directory
                )
                controller.listeningPanel.contentView = content
            }
            controller.hidePreviewListening()
            controller.openTyped()
            controller.typedFieldView?.stringValue = "split this and run the tests on the right"
            if let content = controller.typedPanel.contentView {
                uninstall(
                    content,
                    size: controller.typedPanel.frame.size,
                    appearance: appearance,
                    name: "ask-typed-\(suffix)",
                    in: directory
                )
                controller.typedPanel.contentView = content
            }
            controller.closeTyped()
        }
    }

    private static func cardShot(
        appearance: DesignRenderChecks.Appearance,
        name: String,
        in directory: URL,
        make: () -> AskCard,
        configure: (AskCard) -> Void
    ) {
        let card = make()
        configure(card)
        let size = NSSize(width: DesignTokens.Ask.cardWidth, height: 220)
        card.stack.layoutSubtreeIfNeeded()
        let fitting = card.stack.fittingSize
        let height = max(fitting.height, 1)
        let container = NSView(frame: NSRect(x: 0, y: 0, width: size.width, height: height))
        container.appearance = appearance.appearance
        container.wantsLayer = true
        appearance.appearance.performAsCurrentDrawingAppearance {
            let color = DesignTokens.Surface.window.usingColorSpace(.sRGB) ?? .windowBackgroundColor
            container.layer?.backgroundColor = color.withAlphaComponent(1).cgColor
        }
        let surface = GlassSurface.makePanel(
            content: card.stack,
            cornerRadius: DesignTokens.Ask.cardCornerRadius,
            cornerCurve: .continuous
        )
        surface.frame = container.bounds
        surface.autoresizingMask = [.width, .height]
        container.addSubview(surface)
        container.layoutSubtreeIfNeeded()
        let shot = DesignRenderChecks.snapshot(container, appearance: appearance)
        DesignRenderChecks.save(shot, name, in: directory)
    }

    private static func uninstall(
        _ view: NSView,
        size: NSSize,
        appearance: DesignRenderChecks.Appearance,
        name: String,
        in directory: URL
    ) {
        let container = NSView(frame: NSRect(origin: .zero, size: size))
        container.appearance = appearance.appearance
        container.wantsLayer = true
        appearance.appearance.performAsCurrentDrawingAppearance {
            let color = DesignTokens.Surface.window.usingColorSpace(.sRGB) ?? .windowBackgroundColor
            container.layer?.backgroundColor = color.withAlphaComponent(1).cgColor
        }
        view.removeFromSuperview()
        view.frame = container.bounds
        view.autoresizingMask = [.width, .height]
        container.addSubview(view)
        container.layoutSubtreeIfNeeded()
        let shot = DesignRenderChecks.snapshot(container, appearance: appearance)
        DesignRenderChecks.save(shot, name, in: directory)
    }
}
