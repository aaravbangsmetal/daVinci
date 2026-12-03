import AppKit
import CDavinci
import Darwin

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow?
    private var configStore: ConfigStore?

    var quitsAfterLaunch = false
    private(set) var version = ""

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let raw = davinci_client_version() else {
            fail("davinci_client_version() returned NULL")
        }
        version = String(cString: raw)
        guard !version.isEmpty else {
            fail("davinci_client_version() returned an empty string")
        }

        startConfig()

        let window = AppWindow.make(version: version)
        window.makeKeyAndOrderFront(nil)
        self.window = window
        NSApp.activate()

        if quitsAfterLaunch {
            print("daVinci: window opened with client version \(version)")
            // Let the window reach the server before terminating, so the
            // smoke test proves it opened rather than only constructed.
            perform(#selector(quitAfterLaunchSmokeTest), with: nil, afterDelay: 0.25)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    @objc private func quitAfterLaunchSmokeTest() {
        NSApp.terminate(nil)
    }

    private func startConfig() {
        let store = ConfigStore(url: ConfigFile.defaultURL())
        store.onChange = { config in
            NSApp.appearance = config.appearance.nsAppearance
        }
        store.onError = { error in
            guard let error else { return }
            // The line is the useful part. Never print setting values, which
            // may become passwords or tokens in a later format.
            FileHandle.standardError.write(Data("daVinci: config \(error.description)\n".utf8))
        }
        configStore = store
        store.start()
    }

    private func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("daVinci: \(message)\n".utf8))
        exit(1)
    }
}
