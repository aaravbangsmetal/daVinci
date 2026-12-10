import AppKit
import DaVinciKit
import Foundation

/// Checks for the About window, its version lines and its copy action. Also
/// renders the window for the design evidence.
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
            "about: the release notes link is the releases page",
            AppLinks.releaseNotes?.absoluteString
                == "https://github.com/aaravbangsmetal/daVinci/releases"
        )
        check(
            "about: the repository link is unchanged",
            AppLinks.repository?.absoluteString
                == "https://github.com/aaravbangsmetal/daVinci"
        )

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
              let target = URL(string: "https://example.invalid/release-notes")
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
            releaseNotesURL: target,
            pasteboard: pasteboard
        ) { url in
            opened.append(url)
        }
        guard let window = controller.window else {
            check("about: the window builds", false)
            return
        }
        defer { window.orderOut(nil) }

        check(
            "about: the window is titled and closable only",
            window.styleMask.contains(.titled)
                && window.styleMask.contains(.closable)
                && !window.styleMask.contains(.resizable)
                && !window.styleMask.contains(.miniaturizable)
        )
        check("about: the title is empty", window.title.isEmpty)
        check(
            "about: only the close button is enabled",
            window.standardWindowButton(.closeButton)?.isEnabled == true
                && window.standardWindowButton(.miniaturizeButton)?.isEnabled != true
                && window.standardWindowButton(.zoomButton)?.isEnabled != true
        )

        guard let content = window.contentView else {
            check("about: the window has content", false)
            return
        }
        content.layoutSubtreeIfNeeded()
        check(
            "about: the window is the token width",
            abs(content.frame.width - DesignTokens.About.width) < 0.5
        )
        check(
            "about: the window height fits its content",
            abs(content.frame.height - content.fittingSize.height) < 1.0
        )

        check(
            "about: the window shows the name, bundle version and server version",
            controller.displayedTexts == ["daVinci", "Version 2.3.4", "Server 1.4.2"]
        )
        check("about: the server line is present when known", controller.hasServerLine)
        check(
            "about: Copy Version Info has a document glyph",
            controller.copyButtonTitle == "Copy Version Info"
                && controller.copyButtonImage != nil
        )
        check(
            "about: the link is a real link control with the configured target",
            controller.releaseNotesButtonTitle == "What's new"
                && controller.releaseNotesButtonRole == .link
                && controller.linkTarget == target
        )
        controller.performReleaseNotesAction()
        check(
            "about: the link opens the configured release notes URL",
            opened == [target]
        )

        controller.performCopyAction()
        check(
            "about: Copy writes exactly the shown version lines",
            controller.copiedVersionText == "Version 2.3.4\nServer 1.4.2"
                && pasteboard.string(forType: .string) == "Version 2.3.4\nServer 1.4.2"
        )

        let titles = allButtons(in: content).map(\.title).filter { !$0.isEmpty }
        check(
            "about: no Star control remains",
            !titles.contains {
                $0.localizedCaseInsensitiveContains("star")
                    || $0.localizedCaseInsensitiveContains("github")
            }
        )
        check(
            "about: the only controls are the release link and Copy Version Info",
            titles.count == 2
                && titles.contains("What's new")
                && titles.contains("Copy Version Info")
        )
        let allText = textValues(in: content).joined(separator: "\n")
        check(
            "about: there is no paragraph, licence line or repository button",
            !allText.localizedCaseInsensitiveContains("multiplexer")
                && !allText.localizedCaseInsensitiveContains("MIT")
                && !allText.localizedCaseInsensitiveContains("GitHub")
        )

        let noServer = AboutWindowController(
            clientVersion: "9.8.7",
            daemonVersion: nil,
            bundle: versionBundle.bundle,
            releaseNotesURL: target,
            pasteboard: NSPasteboard(
                name: NSPasteboard.Name("davinci.about.checks.\(UUID().uuidString)")
            )
        )
        defer { noServer.window?.orderOut(nil) }
        check(
            "about: the server row disappears when the status has no version",
            noServer.displayedTexts == ["daVinci", "Version 2.3.4"]
                && !noServer.hasServerLine
                && noServer.copiedVersionText == "Version 2.3.4"
        )
        check(
            "about: the window shrinks when the server row is absent",
            (noServer.window?.contentView?.frame.height ?? 0) < content.frame.height
        )
        let blankServer = AboutWindowController(
            clientVersion: "9.8.7",
            daemonVersion: "   ",
            bundle: versionBundle.bundle,
            releaseNotesURL: target
        )
        defer { blankServer.window?.orderOut(nil) }
        check(
            "about: a blank daemon version leaves the row out",
            !blankServer.hasServerLine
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
