import AppKit
import SwiftUI

public enum DaVinciApplication {
    public static let appName = "daVinci"

    /// Replaces SwiftUI's default menu bar with daVinci's, keeping the
    /// Settings item SwiftUI made for the `Settings` scene so the system owns
    /// that window. Called once the app has finished launching.
    @MainActor
    public static func installMainMenu(delegate: AppDelegate) {
        let app = NSApplication.shared
        let systemSettings = settingsItem(in: app.mainMenu)
        let menu = MainMenuBuilder.make(
            appName: appName,
            settingsTarget: delegate,
            commandTarget: delegate
        )
        if let systemSettings, let ours = settingsItem(in: menu), let appMenu = ours.menu {
            let index = appMenu.index(of: ours)
            systemSettings.menu?.removeItem(systemSettings)
            appMenu.removeItem(ours)
            appMenu.insertItem(systemSettings, at: index)
        }
        app.mainMenu = menu
        app.windowsMenu = menu.items
            .first { $0.submenu?.title == "Window" }?
            .submenu
    }

    /// Opens the Settings scene through its menu item, the one path that
    /// works from AppKit code on every supported macOS.
    @MainActor
    public static func openSettings() {
        guard let item = settingsItem(in: NSApp.mainMenu), let menu = item.menu,
              item.action != #selector(AppDelegate.showSettings(_:))
        else { return }
        menu.performActionForItem(at: menu.index(of: item))
    }

    @MainActor
    private static func settingsItem(in menu: NSMenu?) -> NSMenuItem? {
        menu?.items.first?.submenu?.items.first {
            $0.keyEquivalent == "," && $0.keyEquivalentModifierMask == .command
        }
    }
}

/// The settings window as a SwiftUI scene. It waits for the delegate's model,
/// which exists once the configuration file has loaded at launch.
public struct DaVinciSettingsScene: Scene {
    @ObservedObject private var delegate: AppDelegate

    public init(delegate: AppDelegate) {
        self.delegate = delegate
    }

    public var body: some Scene {
        Settings {
            if let model = delegate.settingsModel {
                SettingsView(model: model)
            }
        }
    }
}
