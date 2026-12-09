import AppKit
import DaVinciKit
import Foundation

@MainActor
enum AppLifecycleChecks {
    static func run(_ check: (String, Bool) -> Void) {
        menuChecks(check)
        runningChecks(check)
        settingsWindowChecks(check)
        selectionChecks(check)
    }

    // MARK: - Menu bar

    private static func menuChecks(_ check: (String, Bool) -> Void) {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        delegate.applicationWillFinishLaunching(
            Notification(name: NSApplication.willFinishLaunchingNotification)
        )

        let titles = app.mainMenu?.items.compactMap { $0.submenu?.title } ?? []
        check(
            "app lifecycle: install builds the app, File, Edit, View, Window and Help menus",
            titles == ["daVinci", "File", "Edit", "View", "Window", "Help"]
        )
        check(
            "app lifecycle: the Window menu is installed",
            app.windowsMenu?.title == "Window"
        )
        check(
            "app lifecycle: the Help menu is installed",
            app.helpMenu?.title == "Help"
        )
        let services = app.mainMenu?.items.first?.submenu?.items.first {
            $0.title == "Services" && $0.submenu === app.servicesMenu
        }
        check(
            "app lifecycle: the app menu lists the Services submenu",
            app.servicesMenu?.title == "Services" && services != nil
        )
        let settingsMenu = app.mainMenu?.items.first?.submenu?.items.first {
            $0.submenu?.title == "Settings"
        }?.submenu
        let settings = settingsMenu?.items.first {
            $0.keyEquivalent == ","
        }
        check(
            "app lifecycle: Settings uses Command-comma and the AppDelegate action",
            settings?.keyEquivalentModifierMask == [.command]
                && settings?.action == #selector(AppDelegate.showSettings(_:))
        )
        check(
            "app lifecycle: the app menu still quits on Command-Q",
            app.mainMenu?.items.first?.submenu?.items.contains {
                $0.action == #selector(NSApplication.terminate(_:)) && $0.keyEquivalent == "q"
            } == true
        )
    }

    // MARK: - Running policy

    private static func runningChecks(_ check: (String, Bool) -> Void) {
        let delegate = AppDelegate()
        check(
            "app lifecycle: hiding the last window does not quit",
            !delegate.applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared)
        )
        check(
            "app lifecycle: a Dock click reopens the app",
            delegate.applicationShouldHandleReopen(
                NSApplication.shared,
                hasVisibleWindows: false
            )
        )
    }

    // MARK: - Settings window

    private static func settingsWindowChecks(_ check: (String, Bool) -> Void) {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("davinci-app-lifecycle-\(UUID().uuidString).toml")
        let controller = SettingsWindowController(model: SettingsModel(url: url, config: .default))
        guard let window = controller.window else {
            check("app lifecycle: Settings has a window", false)
            return
        }

        check(
            "app lifecycle: Settings is titled, closable and full-size",
            window.styleMask.contains(.titled)
                && window.styleMask.contains(.closable)
                && window.styleMask.contains(.fullSizeContentView)
        )
        check(
            "app lifecycle: Settings dims minimise and zoom",
            !window.styleMask.contains(.miniaturizable)
                && !window.styleMask.contains(.resizable)
        )
        check(
            "app lifecycle: Settings uses the unified toolbar",
            window.toolbarStyle == .unified
        )
        check(
            "app lifecycle: Settings bridges toolbars and the title to SwiftUI",
            controller.hosting.sceneBridgingOptions.contains(.toolbars)
                && controller.hosting.sceneBridgingOptions.contains(.title)
        )
        check(
            "app lifecycle: Settings content uses the token size",
            window.contentView?.frame.size == DesignTokens.Size.settingsWindow
        )
        check(
            "app lifecycle: Settings saves its frame",
            window.frameAutosaveName == SettingsWindowController.frameAutosaveName
        )
        check(
            "app lifecycle: Settings is one identified window",
            window.identifier?.rawValue == "settings"
                && !window.isReleasedWhenClosed
                && window.tabbingMode == .disallowed
        )
        check(
            "app lifecycle: Settings cannot enter full screen",
            window.collectionBehavior.contains(.fullScreenNone)
        )

        controller.show()
        let first = controller.window
        controller.show()
        check(
            "app lifecycle: showing Settings twice reuses one window",
            controller.window === first
        )
        window.orderOut(nil)
    }

    // MARK: - Last pane

    private static func selectionChecks(_ check: (String, Bool) -> Void) {
        check(
            "app lifecycle: the last pane uses the settings.lastPane key",
            SettingsSelection.lastPaneKey == "settings.lastPane"
        )

        let suite = "davinci.app-lifecycle.checks"
        guard let defaults = UserDefaults(suiteName: suite) else {
            check("app lifecycle: test defaults are available", false)
            return
        }
        defaults.removePersistentDomain(forName: suite)

        check(
            "app lifecycle: Settings opens on General when nothing is stored",
            SettingsSelection.restoredPaneName(from: defaults) == "general"
        )
        defaults.set("terminal", forKey: SettingsSelection.lastPaneKey)
        check(
            "app lifecycle: Settings restores the last pane",
            SettingsSelection.restoredPaneName(from: defaults) == "terminal"
        )
        defaults.set("not-a-pane", forKey: SettingsSelection.lastPaneKey)
        check(
            "app lifecycle: an unknown stored pane falls back to General",
            SettingsSelection.restoredPaneName(from: defaults) == "general"
        )
        let everyPaneRestores = SettingsView.sectionNames.allSatisfy { name in
            defaults.set(name, forKey: SettingsSelection.lastPaneKey)
            return SettingsSelection.restoredPaneName(from: defaults) == name
        }
        check("app lifecycle: every Settings pane restores", everyPaneRestores)

        defaults.removePersistentDomain(forName: suite)
    }
}
