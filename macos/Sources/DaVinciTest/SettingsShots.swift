import AppKit
import DaVinciKit
import Darwin
import SwiftUI
import TerminalView

/// `--settings-shots <dir>` renders the real Settings window and every pane in
/// light, dark and high-contrast dark to 2x PNG for review. It writes a
/// scratch config and a scratch machine list so no real file is touched.
@MainActor
enum SettingsShots {
    private static let scale: CGFloat = 2

    static func run(arguments: [String]) -> Int {
        guard let flag = arguments.firstIndex(of: "--settings-shots"), flag + 1 < arguments.count else {
            print("usage: davinci-app-test --settings-shots <dir>")
            return 1
        }
        let directory = URL(fileURLWithPath: arguments[flag + 1], isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("davinci-settings-shots-\(UUID().uuidString).toml")
        let state = FileManager.default.temporaryDirectory
            .appendingPathComponent("davinci-settings-shots-state-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        setenv("DAVINCI_STATE_DIR", state.path, 1)
        setenv("DAVINCI_SOCKET", state.appendingPathComponent("run/davincid.sock").path, 1)
        let machines = state.appendingPathComponent(SavedMachineStore.fileName)
        try? FileManager.default.removeItem(at: machines)
        NSApp.setActivationPolicy(.regular)

        let appearances: [(String, NSAppearance.Name)] = [
            ("light", .aqua),
            ("dark", .darkAqua),
            ("high-contrast", .accessibilityHighContrastDarkAqua),
        ]
        var written = 0
        var expected = 0
        for (appearanceName, appearance) in appearances {
            for section in SettingsView.sectionNames {
                expected += 1
                if render(
                    section: section,
                    appearance: appearance,
                    name: "settings-\(section)-\(appearanceName)",
                    directory: directory,
                    scratch: scratch
                ) {
                    written += 1
                }
            }
        }

        // The Shortcuts empty state and recording field, and the toast picker
        // after a click, are part of the evidence for those pages.
        for (appearanceName, appearance) in appearances where appearanceName != "high-contrast" {
            expected += 1
            if render(
                section: "shortcuts",
                appearance: appearance,
                name: "settings-shortcuts-no-results-\(appearanceName)",
                directory: directory,
                scratch: scratch,
                search: "zzzz"
            ) {
                written += 1
            }
            expected += 1
            if render(
                section: "shortcuts",
                appearance: appearance,
                name: "settings-shortcuts-recording-\(appearanceName)",
                directory: directory,
                scratch: scratch,
                interact: { window in
                    pressButton(in: window, label: "Show or Hide daVinci shortcut")
                }
            ) {
                written += 1
            }
            expected += 1
            if render(
                section: "notifications",
                appearance: appearance,
                name: "settings-notifications-clicked-\(appearanceName)",
                directory: directory,
                scratch: scratch,
                interact: { window in
                    clickToastTopSlot(in: window)
                }
            ) {
                written += 1
            }
            expected += 1
            if render(
                section: "terminal",
                appearance: appearance,
                name: "settings-terminal-advanced-font-\(appearanceName)",
                directory: directory,
                scratch: scratch,
                interact: { window in
                    pressButton(in: window, label: "Open Advanced font settings")
                }
            ) {
                written += 1
            }
        }

        // Developer mode adds the daemon, log and diagnostics cards. A scratch
        // config turns it on for one extra capture per appearance.
        var developerConfig = AppConfig.default
        developerConfig.developerMode = true
        for (appearanceName, appearance) in appearances {
            expected += 1
            if render(
                section: "developer",
                appearance: appearance,
                name: "settings-developer-expanded-\(appearanceName)",
                directory: directory,
                scratch: scratch,
                config: developerConfig
            ) {
                written += 1
            }
        }

        // The system search field filters the sidebar and the pane rows. One
        // capture per appearance shows the window with a query typed.
        for (appearanceName, appearance) in appearances where appearanceName != "high-contrast" {
            expected += 1
            if render(
                section: "terminal",
                appearance: appearance,
                name: "settings-terminal-search-\(appearanceName)",
                directory: directory,
                scratch: scratch,
                search: "font"
            ) {
                written += 1
            }
        }

        // The Cursor preview: every shape with the Text and Accent colour in
        // both appearances, captured steady so a blink phase cannot hide the
        // cursor.
        for (appearanceName, appearance) in appearances where appearanceName != "high-contrast" {
            for style in TerminalCursorStyle.allCases {
                for color in [CursorColorMode.text, .accent] {
                    var config = AppConfig.default
                    config.cursorBlinkSpeed = .off
                    config.cursorStyle = style
                    config.cursorColor = color
                    expected += 1
                    if render(
                        section: "terminal",
                        appearance: appearance,
                        name: "settings-terminal-cursor-\(style.rawValue)-\(color.rawValue)-\(appearanceName)",
                        directory: directory,
                        scratch: scratch,
                        config: config
                    ) {
                        written += 1
                    }
                }
            }
        }

        // The populated host state is a second pass over the same pane, with a
        // scratch machines.toml. Empty and populated are both part of the
        // evidence for this pane.
        if writeScratchMachines(to: machines) {
            for (appearanceName, appearance) in appearances {
                expected += 1
                if render(
                    section: "machines",
                    appearance: appearance,
                    name: "settings-machines-populated-\(appearanceName)",
                    directory: directory,
                    scratch: scratch
                ) {
                    written += 1
                }
            }
        }

        // The daemon's running state comes from the status file and socket in
        // the runtime directory. A scratch pair shows the populated Server
        // pane next to the not-running state captured above.
        let socket = state.appendingPathComponent("run/davincid.sock")
        if writeScratchDaemon(socket: socket) {
            for (appearanceName, appearance) in appearances {
                expected += 1
                if render(
                    section: "server",
                    appearance: appearance,
                    name: "settings-server-running-\(appearanceName)",
                    directory: directory,
                    scratch: scratch
                ) {
                    written += 1
                }
            }
        }

        print("settings shots: wrote \(written) images to \(directory.path)")
        return written == expected ? 0 : 1
    }

    private static func render(
        section: String,
        appearance: NSAppearance.Name,
        name: String,
        directory: URL,
        scratch: URL,
        config: AppConfig = .default,
        search: String = "",
        interact: ((NSWindow) -> Bool)? = nil
    ) -> Bool {
        NSApp.appearance = NSAppearance(named: appearance)
        let model = SettingsModel(url: scratch, config: config)
        let controller = SettingsWindowController(
            model: model,
            section: section,
            search: search
        )
        guard let window = controller.window else { return false }
        window.appearance = NSAppearance(named: appearance)
        window.title = SettingsView.title(for: section) ?? section
        window.center()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        if let interact {
            guard interact(window) else {
                window.orderOut(nil)
                controller.close()
                return false
            }
            window.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        }
        let captured = capture(
            window,
            to: directory.appendingPathComponent("\(name).png")
        )
        window.orderOut(nil)
        controller.close()
        return captured
    }

    /// Presses a recorder, which is a real `NSButton` in the view tree.
    private static func pressButton(in window: NSWindow, label: String) -> Bool {
        guard let content = window.contentView else { return false }
        return pressButton(in: content, label: label)
    }

    private static func pressButton(in view: NSView, label: String) -> Bool {
        if view.accessibilityLabel()?.contains(label) == true,
           let button = view as? NSButton {
            button.performClick(nil)
            return true
        }
        for child in view.subviews {
            if pressButton(in: child, label: label) { return true }
        }
        return false
    }

    /// Clicks the middle capsule of the picker's top row. The picker's 96 pt
    /// frame sits 30.5 pt inside the content's trailing edge and its top at
    /// 96 pt from the content top, both measured in the 2x render.
    private static func clickToastTopSlot(in window: NSWindow) -> Bool {
        guard let content = window.contentView else { return false }
        let bounds = content.bounds
        let x = bounds.width - 30.5
            - DesignTokens.SettingsNotifications.positionWidth
            + DesignTokens.SettingsNotifications.positionInset
            + DesignTokens.SettingsNotifications.positionSlotWidth
            + DesignTokens.SettingsNotifications.positionSlotGap
            + DesignTokens.SettingsNotifications.positionSlotWidth / 2
        let y = bounds.height - 96
            - DesignTokens.SettingsNotifications.positionTopInset
            - DesignTokens.SettingsNotifications.positionSlotHeight / 2
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(
                with: type,
                location: NSPoint(x: x, y: y),
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: type == .leftMouseDown ? 1 : 0
            ) else { return false }
            window.sendEvent(event)
        }
        return true
    }

    private static func writeScratchMachines(to url: URL) -> Bool {
        guard let build = MachineHost(rawValue: "dev@build.example.com:2222"),
              let ci = MachineHost(rawValue: "ci.example.com")
        else { return false }
        let machines = [
            SavedMachine(host: build, identityFile: "~/.ssh/id_ed25519"),
            SavedMachine(host: ci),
        ]
        do {
            try Data(SavedMachineStore.render(machines).utf8).write(to: url, options: [.atomic])
            return true
        } catch {
            return false
        }
    }

    /// Writes the status file the daemon keeps beside its socket and touches
    /// the socket path. The values are the daemon's own format; the pane reads
    /// them exactly as it reads a live daemon's file.
    private static func writeScratchDaemon(socket: URL) -> Bool {
        let directory = socket.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
            let started = Int(Date().timeIntervalSince1970 * 1000) - 3 * 60 * 60 * 1000
            let status = """
            {"daemon_id":"5f0c1a94b3d24e6fa871c2d09e13b5d7","pid":5150,\
            "started_wall_ms":\(started),"started_mono_ms":1000,\
            "crash_recovered":false,"phase":"running","clients":1,\
            "panes":3,"log_failures":0}
            """
            try Data((status + "\n").utf8).write(
                to: directory.appendingPathComponent("davincid.status.json"),
                options: [.atomic]
            )
            try Data().write(to: directory.appendingPathComponent("davincid.log"))
            try Data().write(to: socket)
            return true
        } catch {
            return false
        }
    }

    /// Draws the frame view into a 2x bitmap so the capture has the same pixel
    /// density on every display and needs no Screen Recording permission.
    private static func capture(_ window: NSWindow, to url: URL) -> Bool {
        guard let view = window.contentView?.superview else { return false }
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0 else { return false }
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(bounds.width * scale),
            pixelsHigh: Int(bounds.height * scale),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return false }
        rep.size = bounds.size
        view.cacheDisplay(in: bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? data.write(to: url)) != nil
    }
}
