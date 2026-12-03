import AppKit
import SwiftUI

/// Owns the single settings window. Closing it keeps the model so reopening
/// shows the current file values instead of a stale copy, and a save made
/// while the window was closed still follows the same merge path.
@MainActor
public final class SettingsWindowController {
    private let model: SettingsModel
    private var window: NSWindow?

    public init(model: SettingsModel) {
        self.model = model
    }

    public var isVisible: Bool { window?.isVisible ?? false }

    public func show() {
        if window == nil {
            let hosting = NSHostingController(rootView: SettingsView(model: model))
            let window = NSWindow(contentViewController: hosting)
            window.title = "Settings"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.setContentSize(NSSize(width: 560, height: 620))
            window.center()
            window.setFrameAutosaveName("davinci.settings")
            self.window = window
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    public func applyExternal(_ config: AppConfig) {
        model.applyExternal(config)
    }

    public func applyExternalError(_ error: ConfigError?) {
        model.applyExternalError(error)
    }
}
