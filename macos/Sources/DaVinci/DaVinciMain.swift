import AppKit
import BrowserPane
import DaVinciKit

@main
enum DaVinciMain {
    /// `NSApplication.delegate` is weak, so the entry point holds the delegate
    /// for the life of the process.
    @MainActor private static var delegate: AppDelegate?

    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        Self.delegate = delegate
        app.delegate = delegate
        app.run()
    }
}
