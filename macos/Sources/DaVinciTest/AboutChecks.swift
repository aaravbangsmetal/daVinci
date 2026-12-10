import AppKit
import DaVinciKit
import Foundation

/// Checks for the About window, the app menu's Settings item and the
/// quick-connect panel's fixed slot.
@MainActor
enum AboutChecks {
    static func run(_ check: (String, Bool) -> Void) {
        panelChecks(check)
        windowChecks(check)
        quickConnectChecks(check)
    }

    private static func panelChecks(_ check: (String, Bool) -> Void) {
        check("about: the app keeps its name", AboutPanel.applicationName == "daVinci")
        let version = AboutPanel.versionText(clientVersion: "9.8.7")
        check(
            "about: the version line names the release and build",
            version.hasPrefix("Version 9.8.7 (") && version.hasSuffix(")")
        )
        check(
            "about: the repository link is the daVinci repository",
            AppLinks.repository?.absoluteString
                == "https://github.com/aaravbangsmetal/daVinci"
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
        try? FileManager.default.removeItem(at: socket)
        check(
            "about: no running daemon shows no daemon line",
            AboutPanel.localDaemonVersion(socketPath: socket.path) == nil
        )
    }

    private static func windowChecks(_ check: (String, Bool) -> Void) {
        var opened = 0
        let controller = AboutWindowController(
            clientVersion: "9.8.7",
            daemonVersion: "1.4.2"
        ) {
            opened += 1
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
        check(
            "about: the window has the token width",
            abs((window.contentView?.frame.width ?? 0) - DesignTokens.About.width) < 0.5
        )

        let texts = controller.displayedTexts
        check(
            "about: the window shows icon, name, version and daemon version",
            texts.count == 3
                && texts[0] == "daVinci"
                && texts[1].hasPrefix("Version 9.8.7 (")
                && texts[2] == "davincid 1.4.2"
        )
        check("about: the daemon line is present when known", controller.hasDaemonLine)
        check(
            "about: the repository button is native and labelled",
            controller.repositoryButtonTitle == "Star on GitHub"
                && controller.repositoryButtonImage != nil
        )
        controller.performRepositoryAction()
        check("about: the Star button opens the repository", opened == 1)

        let allText = textValues(in: window.contentView).joined(separator: "\n")
        check(
            "about: there is no paragraph, licence line or copy action",
            !allText.localizedCaseInsensitiveContains("multiplexer")
                && !allText.localizedCaseInsensitiveContains("MIT")
                && !allText.localizedCaseInsensitiveContains("Copy Version")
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
