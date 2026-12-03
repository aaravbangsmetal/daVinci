import AppKit
import CDavinci
import DaVinciKit
import Darwin

@main
struct DaVinciTestMain {
    @MainActor
    static func main() {
        // AppKit needs the shared application before menus and windows exist.
        _ = NSApplication.shared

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

        let menu = MainMenuBuilder.make(appName: "daVinci")
        check("main menu has three top-level menus", menu.numberOfItems == 3)

        let appMenu = menu.item(at: 0)?.submenu
        let quit = appMenu?.items.last
        check("app menu ends with Quit", quit?.action == #selector(NSApplication.terminate(_:)))
        check("Quit uses Command-Q", quit?.keyEquivalent == "q")

        let windowMenu = menu.item(at: 2)?.submenu
        check(
            "window menu starts with Minimize",
            windowMenu?.items.first?.action == #selector(NSWindow.performMiniaturize(_:))
        )

        let window = AppWindow.make(version: version)
        check("window title carries the Zig version", window.title == "daVinci \(version)")
        check("window is resizable", window.styleMask.contains(.resizable))

        InteractionChecks.run(check)
        FailureChecks.run(check)
        RestoreChecks.run(check)

        if failures == 0 {
            print("all app-shell tests passed")
            exit(0)
        }
        print("\(failures) app-shell test(s) failed")
        exit(1)
    }
}
