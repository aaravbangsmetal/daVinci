import AppKit
import DaVinciKit
import SwiftUI

/// `--settings-shots <dir>` renders every Settings section in light and dark
/// to PNG for review. It writes a scratch config so no real file is touched.
@MainActor
enum SettingsShots {
    static func run(arguments: [String]) -> Int {
        guard let flag = arguments.firstIndex(of: "--settings-shots"), flag + 1 < arguments.count else {
            print("usage: davinci-app-test --settings-shots <dir>")
            return 1
        }
        let directory = URL(fileURLWithPath: arguments[flag + 1], isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("davinci-settings-shots-\(UUID().uuidString).toml")
        NSApp.setActivationPolicy(.regular)

        var written = 0
        for (appearanceName, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            for section in SettingsView.sectionNames {
                let model = SettingsModel(url: scratch, config: .default)
                let hosting = NSHostingController(rootView: SettingsView(model: model, section: section))
                hosting.sceneBridgingOptions = [.toolbars, .title]
                let window = NSWindow(contentViewController: hosting)
                window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
                window.setContentSize(NSSize(width: 880, height: 720))
                window.appearance = NSAppearance(named: appearance)
                window.center()
                window.orderFrontRegardless()
                RunLoop.main.run(until: Date().addingTimeInterval(0.8))
                if capture(window, to: directory.appendingPathComponent("settings-\(section)-\(appearanceName).png")) {
                    written += 1
                }
                window.orderOut(nil)
            }
        }
        print("settings shots: wrote \(written) images to \(directory.path)")
        return written > 0 ? 0 : 1
    }

    /// Prefers a real window capture so materials render as on screen; falls
    /// back to drawing the frame view when capture is not permitted.
    private static func capture(_ window: NSWindow, to url: URL) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-x", "-o", "-l", String(window.windowNumber), url.path]
        try? process.run()
        process.waitUntilExit()
        if process.terminationStatus == 0, FileManager.default.fileExists(atPath: url.path) {
            return true
        }
        guard let view = window.contentView?.superview,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else { return false }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? data.write(to: url)) != nil
    }
}
