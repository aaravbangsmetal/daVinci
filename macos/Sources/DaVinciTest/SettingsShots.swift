import AppKit
import DaVinciKit
import SwiftUI

/// `--settings-shots <dir>` renders every Settings section in light, dark and
/// high-contrast dark to 2x PNG for review. It writes a scratch config so no
/// real file is touched.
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
        NSApp.setActivationPolicy(.regular)

        let appearances: [(String, NSAppearance.Name)] = [
            ("light", .aqua),
            ("dark", .darkAqua),
            ("high-contrast", .accessibilityHighContrastDarkAqua),
        ]
        var written = 0
        for (appearanceName, appearance) in appearances {
            NSApp.appearance = NSAppearance(named: appearance)
            for section in SettingsView.sectionNames {
                let model = SettingsModel(url: scratch, config: .default)
                let hosting = NSHostingController(rootView: SettingsView(model: model, section: section))
                hosting.sceneBridgingOptions = [.toolbars, .title]
                hosting.sizingOptions = []
                let window = NSWindow(contentViewController: hosting)
                window.styleMask = [.titled, .closable, .fullSizeContentView]
                window.toolbarStyle = .unified
                window.setContentSize(DesignTokens.Size.settingsWindow)
                window.title = SettingsView.title(for: section) ?? section
                window.appearance = NSAppearance(named: appearance)
                window.center()
                NSApp.activate()
                window.makeKeyAndOrderFront(nil)
                RunLoop.main.run(until: Date().addingTimeInterval(0.8))
                if capture(window, to: directory.appendingPathComponent("settings-\(section)-\(appearanceName).png")) {
                    written += 1
                }
                window.orderOut(nil)
            }
        }
        print("settings shots: wrote \(written) images to \(directory.path)")
        return written == SettingsView.sectionNames.count * appearances.count ? 0 : 1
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
