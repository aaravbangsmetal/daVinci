import AppKit

public enum DaVinciApplication {
    public static let appName = "daVinci"

    /// Starts the AppKit event loop. `--smoke-test` opens the window, proves
    /// the Zig call, and quits so a script can verify the whole path.
    @MainActor
    public static func run(arguments: [String] = CommandLine.arguments) {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)

        let delegate = AppDelegate()
        delegate.quitsAfterLaunch = arguments.contains("--smoke-test")

        // No icon is installed: AppKit's default application icon is the
        // intended Dock and About artwork.

        let menu = MainMenuBuilder.make(
            appName: appName,
            settingsTarget: delegate,
            commandTarget: delegate
        )
        app.mainMenu = menu
        app.windowsMenu = menu.items
            .first { $0.submenu?.title == "Window" }?
            .submenu

        app.delegate = delegate
        app.run()
    }
}
