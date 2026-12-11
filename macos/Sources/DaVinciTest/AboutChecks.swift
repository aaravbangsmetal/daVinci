import AppKit
import DaVinciKit
import Foundation

/// Checks for the About window, its wide two-column layout, its version lines
/// and its repository actions. Also renders the window for the design evidence.
@MainActor
enum AboutChecks {
    static func run(_ check: (String, Bool) -> Void) {
        panelChecks(check)
        windowChecks(check)
        quickConnectChecks(check)
    }

    private static func panelChecks(_ check: (String, Bool) -> Void) {
        check("about: the app keeps its name", AboutPanel.applicationName == "daVinci")
        check(
            "about: the version line is Version <short version>",
            AboutPanel.versionText(clientVersion: "9.8.7") == "Version 9.8.7"
        )
        check(
            "about: the server line names the daemon version",
            AboutPanel.serverText(version: "1.4.2") == "Server 1.4.2"
        )
        check(
            "about: the repository link is one constant",
            AppLinks.repository?.absoluteString
                == "https://github.com/aaravbangsmetal/daVinci"
        )

        if let repository = URL(string: "https://example.invalid/daVinci") {
            check(
                "about: the description names the licence and the repository host",
                AboutPanel.descriptionText(repositoryURL: repository)
                    == "MIT licensed. Source at example.invalid."
            )
            check(
                "about: copy text is the URL and the clone line",
                AboutPanel.repositoryCopyText(repositoryURL: repository)
                    == "https://example.invalid/daVinci\nClone with: git clone https://example.invalid/daVinci"
            )
        } else {
            check("about: the description fixture builds", false)
        }

        guard let versionBundle = makeBundle(shortVersion: "2.3.4", build: "7"),
              let emptyBundle = makeBundle(shortVersion: nil, build: nil),
              let zeroVersionBundle = makeBundle(shortVersion: "0.0.0", build: "1")
        else {
            check("about: the test bundles build", false)
            return
        }
        defer {
            try? FileManager.default.removeItem(at: versionBundle.directory)
            try? FileManager.default.removeItem(at: emptyBundle.directory)
            try? FileManager.default.removeItem(at: zeroVersionBundle.directory)
        }
        check(
            "about: the version comes from the bundle",
            AboutPanel.version(clientVersion: "9.8.7", bundle: versionBundle.bundle) == "2.3.4"
        )
        check(
            "about: the version line carries the bundle short version, not the build",
            AboutPanel.versionText(clientVersion: "9.8.7", bundle: versionBundle.bundle)
                == "Version 2.3.4"
        )
        check(
            "about: a bundle without a short version falls back to the client version",
            AboutPanel.versionText(clientVersion: "9.8.7", bundle: emptyBundle.bundle)
                == "Version 9.8.7"
        )
        check(
            "about: a placeholder 0.0.0 version falls back to the client version",
            AboutPanel.versionText(clientVersion: "9.8.7", bundle: zeroVersionBundle.bundle)
                == "Version 9.8.7"
        )

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("davinci-about-\(UUID().uuidString)", isDirectory: true)
        let run = directory.appendingPathComponent("run", isDirectory: true)
        try? FileManager.default.createDirectory(at: run, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let socket = run.appendingPathComponent("davincid.sock")
        try? Data().write(to: socket)
        let status = run.appendingPathComponent("davincid.status.json")
        let json = """
        {"daemon_id":"0123456789abcdef0123456789abcdef","pid":42,\
        "started_wall_ms":0,"phase":"running","version":"1.4.2"}
        """
        try? Data(json.utf8).write(to: status)
        check(
            "about: a daemon that reports a version shows it",
            AboutPanel.localDaemonVersion(socketPath: socket.path) == "1.4.2"
        )
        let noVersionJSON = """
        {"daemon_id":"0123456789abcdef0123456789abcdef","pid":42,\
        "started_wall_ms":0,"phase":"running"}
        """
        try? Data(noVersionJSON.utf8).write(to: status)
        check(
            "about: a daemon without a version has no server line",
            AboutPanel.localDaemonVersion(socketPath: socket.path) == nil
        )
        try? FileManager.default.removeItem(at: socket)
        check(
            "about: no running daemon shows no daemon line",
            AboutPanel.localDaemonVersion(socketPath: socket.path) == nil
        )
    }

    private static func windowChecks(_ check: (String, Bool) -> Void) {
        guard let versionBundle = makeBundle(shortVersion: "2.3.4", build: "7"),
              let repository = URL(string: "https://example.invalid/daVinci")
        else {
            check("about: the window fixture builds", false)
            return
        }
        defer { try? FileManager.default.removeItem(at: versionBundle.directory) }

        var opened: [URL] = []
        let pasteboard = NSPasteboard(
            name: NSPasteboard.Name("davinci.about.checks.\(UUID().uuidString)")
        )
        let controller = AboutWindowController(
            clientVersion: "9.8.7",
            daemonVersion: "1.4.2",
            bundle: versionBundle.bundle,
            repositoryURL: repository,
            pasteboard: pasteboard
        ) { url in
            opened.append(url)
        }
        guard let window = controller.window, let content = window.contentView else {
            check("about: the window builds", false)
            return
        }
        defer { window.orderOut(nil) }
        content.layoutSubtreeIfNeeded()

        check(
            "about: the window is titled and closable only",
            window.styleMask.contains(.titled)
                && window.styleMask.contains(.closable)
                && !window.styleMask.contains(.resizable)
                && !window.styleMask.contains(.miniaturizable)
        )
        check("about: the title is empty", window.title.isEmpty)
        check("about: there is no toolbar", window.toolbar == nil)
        check(
            "about: only the close button is enabled",
            window.standardWindowButton(.closeButton)?.isEnabled == true
                && window.standardWindowButton(.miniaturizeButton)?.isEnabled != true
                && window.standardWindowButton(.zoomButton)?.isEnabled != true
        )

        let size = content.frame.size
        check(
            "about: the window is the token width",
            abs(size.width - DesignTokens.About.width) < 0.5
        )
        check(
            "about: the window height fits its content",
            abs(size.height - content.fittingSize.height) < 1.0
        )
        check(
            "about: the window is wider than it is tall",
            size.width > size.height
        )

        check(
            "about: the window shows the name, both versions and the description",
            controller.displayedTexts
                == ["daVinci", "Version 2.3.4", "Server 1.4.2",
                    "MIT licensed. Source at example.invalid."]
        )
        check("about: the server line is present when known", controller.hasServerLine)
        check(
            "about: the description line names the licence and the host",
            controller.descriptionText == "MIT licensed. Source at example.invalid."
        )

        let icon = controller.iconFrameInContent
        let name = controller.nameFrameInContent
        let version = controller.versionFrameInContent
        let description = controller.descriptionFrameInContent
        let margin = DesignTokens.Space.xxxl
        check(
            "about: the icon is the About token size at the leading edge",
            abs(icon.width - DesignTokens.About.icon) < 0.5
                && abs(icon.height - DesignTokens.About.icon) < 0.5
                && abs(icon.minX - margin) < 0.5
        )
        check(
            "about: the icon is vertically centred",
            abs(icon.midY - size.height / 2) < 1.0
        )
        check(
            "about: the right column starts to the right of the icon",
            name.minX > icon.maxX
                && version.minX > icon.maxX
                && description.minX > icon.maxX
        )
        check(
            "about: the name, version and description stack top to bottom",
            name.minY > version.maxY
                && version.minY > description.maxY
        )
        check(
            "about: the text is left-aligned with the right column",
            abs(name.minX - version.minX) < 0.5
                && abs(name.minX - description.minX) < 0.5
        )

        let copy = controller.copyButtonFrameInContent
        let star = controller.starButtonFrameInContent
        let copyAligned = controller.copyButtonAlignmentFrameInContent
        let starAligned = controller.starButtonAlignmentFrameInContent
        let actions = controller.actionRowFrameInContent
        check(
            "about: the actions sit on one row at the bottom trailing edge",
            abs(copy.midY - star.midY) < 0.5
                && abs(actions.maxX - (size.width - margin)) < 0.5
                && abs(actions.minY - margin) < 0.5
                && copyAligned.maxX <= starAligned.minX
                && copyAligned.maxY < description.minY
                && actions.minX >= icon.maxX
        )
        check(
            "about: the buttons are one standard push-button row",
            controller.copyButtonTitle == "Copy Repository Link"
                && controller.starButtonTitle == "Star on GitHub"
                && allButtons(in: content).count == 2
                && allButtons(in: content).allSatisfy { $0.bezelStyle == .push }
        )
        check(
            "about: both buttons accept keyboard focus",
            controller.buttonsAcceptKeyboardFocus
        )

        controller.performCopyAction()
        let expectedCopy = "https://example.invalid/daVinci\n"
            + "Clone with: git clone https://example.invalid/daVinci"
        check(
            "about: Copy Repository Link writes the URL and the clone line",
            pasteboard.string(forType: .string) == expectedCopy
                && controller.copiedRepositoryText == expectedCopy
        )

        controller.performStarAction()
        check(
            "about: Star on GitHub opens the repository URL",
            opened == [repository]
        )

        let titles = allButtons(in: content).map(\.title)
        check(
            "about: no What's new, copy-version or acknowledgement control remains",
            !titles.contains {
                $0.localizedCaseInsensitiveContains("what's new")
                    || $0.localizedCaseInsensitiveContains("copy version")
                    || $0.localizedCaseInsensitiveContains("acknowledg")
                    || $0.localizedCaseInsensitiveContains("contribute")
            }
        )
        let allText = textValues(in: content).joined(separator: "\n")
        check(
            "about: no removed row is present as text",
            !allText.localizedCaseInsensitiveContains("what's new")
                && !allText.localizedCaseInsensitiveContains("acknowledg")
                && !allText.localizedCaseInsensitiveContains("contribute")
        )

        let noServer = AboutWindowController(
            clientVersion: "9.8.7",
            daemonVersion: nil,
            bundle: versionBundle.bundle,
            repositoryURL: repository,
            pasteboard: NSPasteboard(
                name: NSPasteboard.Name("davinci.about.checks.\(UUID().uuidString)")
            )
        )
        defer { noServer.window?.orderOut(nil) }
        noServer.window?.contentView?.layoutSubtreeIfNeeded()
        check(
            "about: the server line disappears when the status has no version",
            noServer.displayedTexts
                == ["daVinci", "Version 2.3.4",
                    "MIT licensed. Source at example.invalid."]
                && !noServer.hasServerLine
        )
        check(
            "about: the window keeps at least the icon's height without the server line",
            (noServer.contentSize?.height ?? 0) >= DesignTokens.About.icon
                + DesignTokens.Space.xxxl * 2 - 1
        )
        let blankServer = AboutWindowController(
            clientVersion: "9.8.7",
            daemonVersion: "   ",
            bundle: versionBundle.bundle,
            repositoryURL: repository
        )
        defer { blankServer.window?.orderOut(nil) }
        check(
            "about: a blank daemon version leaves the row out",
            !blankServer.hasServerLine
        )

        var openedWithoutRepository: [URL] = []
        let noRepository = AboutWindowController(
            clientVersion: "9.8.7",
            daemonVersion: nil,
            bundle: versionBundle.bundle,
            repositoryURL: nil
        ) { url in
            openedWithoutRepository.append(url)
        }
        defer { noRepository.window?.orderOut(nil) }
        check(
            "about: without a repository URL the actions are disabled",
            !noRepository.buttonsAcceptKeyboardFocus
                && noRepository.descriptionText == "MIT licensed."
                && noRepository.copiedRepositoryText.isEmpty
        )
        noRepository.performCopyAction()
        noRepository.performStarAction()
        check(
            "about: the disabled actions do nothing",
            openedWithoutRepository.isEmpty
        )

        // Escape closes the window through the About window's key handling.
        controller.show()
        let escape = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}",
            isARepeat: false,
            keyCode: 53
        )
        if let escape {
            window.keyDown(with: escape)
        }
        check("about: Escape closes the window", !window.isVisible)

        controller.show()
        window.performClose(nil)
        check("about: Command-W closes the window", !window.isVisible)
    }

    /// The About content in the offscreen design evidence. The window frame
    /// itself belongs to WindowServer, so the render shows the content.
    static func renderDesignShot(appearance: DesignRenderChecks.Appearance) -> Shot? {
        let controller = AboutWindowController(
            clientVersion: "0.1.0",
            daemonVersion: "0.1.0"
        )
        guard let content = controller.window?.contentView else { return nil }
        content.removeFromSuperview()
        let container = NSView(frame: content.bounds)
        container.appearance = appearance.appearance
        container.wantsLayer = true
        appearance.appearance.performAsCurrentDrawingAppearance {
            container.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        }
        content.appearance = appearance.appearance
        content.frame = container.bounds
        container.addSubview(content)
        return DesignRenderChecks.snapshot(container, appearance: appearance)
    }

    private static func quickConnectChecks(_ check: (String, Bool) -> Void) {
        let panel = QuickConnectPanel()
        defer { panel.close() }

        check("quick connect: the hint is centred", panel.hintAlignment == .center)
        let emptyHeight = panel.contentSize.height
        let emptySlot = panel.rowSlotHeight
        check(
            "quick connect: the empty state reserves one row",
            abs(emptySlot - DesignTokens.Height.quickConnectRow) < 0.5
                && emptyHeight > 0
        )
        panel.enter("a.example")
        let resultHeight = panel.contentSize.height
        check(
            "quick connect: one result has the same height as the empty state",
            abs(resultHeight - emptyHeight) < 0.5
                && abs(panel.rowSlotHeight - emptySlot) < 0.5
        )
        panel.enter("")
        check(
            "quick connect: clearing the field restores the same height",
            abs(panel.contentSize.height - emptyHeight) < 0.5
        )

        if let surface = panel.window?.contentView, let content = panel.contentView {
            check(
                "quick connect: the panel uses the system glass",
                DesignRenderChecks.glassProblems(
                    in: surface,
                    content: content,
                    radius: panel.outerCornerRadius
                ).isEmpty
            )
            check(
                "quick connect: the panel draws no hand-made border",
                DesignRenderChecks.borderProblems(in: surface).isEmpty
            )
        }
    }

    // MARK: - Helpers

    private struct TestBundle {
        let bundle: Bundle
        let directory: URL
    }

    private static func makeBundle(shortVersion: String?, build: String?) -> TestBundle? {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("davinci-about-\(UUID().uuidString).bundle", isDirectory: true)
        let contents = directory.appendingPathComponent("Contents", isDirectory: true)
        var info: [String: Any] = [
            "CFBundleIdentifier": "com.davinci.about.checks",
            "CFBundlePackageType": "APPL",
        ]
        if let shortVersion { info["CFBundleShortVersionString"] = shortVersion }
        if let build { info["CFBundleVersion"] = build }
        do {
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(
                fromPropertyList: info,
                format: .xml,
                options: 0
            )
            try data.write(to: contents.appendingPathComponent("Info.plist"))
        } catch {
            try? FileManager.default.removeItem(at: directory)
            return nil
        }
        guard let bundle = Bundle(url: directory) else {
            try? FileManager.default.removeItem(at: directory)
            return nil
        }
        return TestBundle(bundle: bundle, directory: directory)
    }

    private static func allButtons(in view: NSView?) -> [NSButton] {
        guard let view else { return [] }
        var buttons: [NSButton] = []
        if let button = view as? NSButton {
            buttons.append(button)
        }
        for subview in view.subviews {
            buttons.append(contentsOf: allButtons(in: subview))
        }
        return buttons
    }

    private static func textValues(in view: NSView?) -> [String] {
        guard let view else { return [] }
        var values: [String] = []
        if let label = view as? NSTextField, !label.isHidden, !label.stringValue.isEmpty {
            values.append(label.stringValue)
        }
        if let button = view as? NSButton, !button.isHidden, !button.title.isEmpty {
            values.append(button.title)
        }
        for child in view.subviews {
            values.append(contentsOf: textValues(in: child))
        }
        return values
    }
}
