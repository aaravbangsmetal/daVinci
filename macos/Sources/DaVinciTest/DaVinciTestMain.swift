import AppKit
import BrowserPane
import CDavinci
import DaVinciKit
import Darwin

@main
struct DaVinciTestMain {
    @MainActor
    static func main() async {
        // AppKit needs the shared application before menus and windows exist.
        _ = NSApplication.shared

        if CommandLine.arguments.contains("--settings-shots") {
            exit(Int32(SettingsShots.run(arguments: CommandLine.arguments)))
        }

        // `--design` renders the chrome offscreen and checks its pixels only.
        if CommandLine.arguments.contains("--design") {
            let failures = DesignRenderChecks.run(arguments: CommandLine.arguments)
            print(failures == 0 ? "all design render checks passed" : "\(failures) design render check(s) failed")
            exit(failures == 0 ? 0 : 1)
        }

        var failures = 0
        func check(_ name: String, _ condition: Bool) {
            if condition {
                print("ok: \(name)")
            } else {
                print("FAIL: \(name)")
                failures += 1
            }
        }

        guard let raw = davinci_client_version() else {
            print("FAIL: davinci_client_version() returned NULL")
            exit(1)
        }
        let version = String(cString: raw)
        check("Zig version is non-empty", !version.isEmpty)
        check(
            "Zig version is dotted numbers",
            version.split(separator: ".").count >= 2
                && version.allSatisfy { $0.isNumber || $0 == "." }
        )

        // The third assertion site for the C ABI layout (C, Zig and Swift).
        check("ABI cell is 16 bytes", MemoryLayout<davinci_cell>.size == 16)
        check("ABI cell text is first", MemoryLayout<davinci_cell>.offset(of: \.text) == 0)
        check("ABI cell flags are last", MemoryLayout<davinci_cell>.offset(of: \.flags) == 15)
        check("ABI row id is 16 bytes", MemoryLayout<davinci_row_id>.size == 16)
        check("ABI frame size is first", MemoryLayout<davinci_frame>.offset(of: \.size) == 0)
        check("ABI frame sequence offset", MemoryLayout<davinci_frame>.offset(of: \.sequence) == 64)
        check("ABI frame cells offset", MemoryLayout<davinci_frame>.offset(of: \.cells) == 88)
        check("ABI frame is 160 bytes", MemoryLayout<davinci_frame>.size == 160)
        check("ABI view size is 16 bytes", MemoryLayout<davinci_view_size>.size == 16)

        let menu = MainMenuBuilder.make(appName: "daVinci")
        check("main menu has six top-level menus", menu.numberOfItems == 6)

        let appMenu = menu.item(at: 0)?.submenu
        let quit = appMenu?.items.last
        check("app menu ends with Quit", quit?.action == #selector(NSApplication.terminate(_:)))
        check("Quit uses Command-Q", quit?.keyEquivalent == "q")
        let settings = appMenu?.items.first { $0.keyEquivalent == "," }
        check(
            "app menu opens Settings on Command-comma",
            settings?.action == #selector(AppDelegate.showSettings(_:))
        )

        let fileMenu = menu.items.first { $0.submenu?.title == "File" }?.submenu
        let newSession = fileMenu?.items.first {
            $0.representedObject as? String == MenuCommand.newSession.rawValue
        }
        check("file menu opens a session on Command-N", newSession?.keyEquivalent == "n")
        let newWindow = fileMenu?.items.first {
            $0.representedObject as? String == MenuCommand.newWindow.rawValue
        }
        check(
            "file menu opens a window on Shift-Command-N",
            newWindow?.keyEquivalent == "n"
                && newWindow?.keyEquivalentModifierMask == [.command, .shift]
        )
        let closeSession = fileMenu?.items.first {
            $0.representedObject as? String == MenuCommand.closeSession.rawValue
        }
        check(
            "file menu closes a session on Shift-Command-W",
            closeSession?.keyEquivalent == "w"
                && closeSession?.keyEquivalentModifierMask == [.command, .shift]
        )
        check(
            "file menu has the session list and rename commands",
            fileMenu?.items.contains { $0.title == "Open Session" } == true
                && fileMenu?.items.contains { $0.title == "Rename Session\u{2026}" } == true
        )

        let editMenu = menu.items.first { $0.submenu?.title == "Edit" }?.submenu
        let finder = editMenu?.items.first { $0.keyEquivalent == "k" }
        check(
            "edit menu opens the Command Palette on Command-K",
            finder?.action == #selector(FinderPanelController.showFinder(_:))
                && finder?.title == "Command Palette\u{2026}"
        )

        let viewMenu = menu.items.first { $0.submenu?.title == "View" }?.submenu
        let splitRight = viewMenu?.items.first {
            $0.representedObject as? String == MenuCommand.splitRight.rawValue
        }
        let closePane = viewMenu?.items.first {
            $0.representedObject as? String == MenuCommand.closePane.rawValue
        }
        let focusDown = viewMenu?.items.first {
            $0.representedObject as? String == MenuCommand.focusDown.rawValue
        }
        check(
            "View menu splits with Command-D",
            splitRight?.keyEquivalent == "d"
                && splitRight?.keyEquivalentModifierMask == [.command]
        )
        check(
            "View menu closes a pane with Option-Command-W",
            closePane?.keyEquivalent == "w"
                && closePane?.keyEquivalentModifierMask == [.command, .option]
        )
        check(
            "View menu focuses down with Option-Command-Down",
            focusDown?.keyEquivalent == String(UnicodeScalar(NSDownArrowFunctionKey)!)
                && focusDown?.keyEquivalentModifierMask == [.command, .option]
        )

        let windowMenu = menu.items.first { $0.submenu?.title == "Window" }?.submenu
        check(
            "window menu starts with Minimize",
            windowMenu?.items.first?.action == #selector(NSWindow.performMiniaturize(_:))
        )

        let window = AppWindow.make(version: version)
        check("window title carries the Zig version", window.title == "daVinci \(version)")
        check("window is resizable", window.styleMask.contains(.resizable))

        AccessibilityChecks.run(check)
        ConfigChecks.run(check)
        PaneProgramChecks.run(check)
        ThemeChecks.run(check)
        InteractionChecks.run(check)
        await NotificationChecks.run(check)
        FailureChecks.run(check)
        RestoreChecks.run(check)
        TabChecks.run(check)
        BrowserIsolationChecks.run(check)
        BrowserLoadingChecks.run(check)
        DragDropChecks.run(check)
        UndoChecks.run(check)
        DirectoryChecks.run(check)
        FindChecks.run(check)
        FinderChecks.run(check)
        BrowserPaneChecks.run(check)
        OpenHereChecks.run(check)
        FirstRunChecks.run(check)
        ChromeChecks.run(check)
        AppLifecycleChecks.run(check)
        TerminalPaneChecks.run(check)
        TerminalUXChecks.run(check)
        TerminalSplitChecks.run(check)
        WindowsChecks.run(check)
        MachineChecks.run(check)
        ShortcutChecks.run(check)
        RemoteChecks.run(check)
        RemoteVersionBridgeChecks.run(check)
        RemoteFileChecks.run(check)
        UpdatesChecks.run(check)
        SettingsChecks.run(check)
        LaunchAgentChecks.run(check)
        DaemonUpdateChecks.run(check)
        RemoteInstallChecks.run(check)

        if failures == 0 {
            print("all app-shell tests passed")
            exit(0)
        }
        print("\(failures) app-shell test(s) failed")
        exit(1)
    }
}
