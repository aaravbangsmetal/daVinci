import AppKit
import SwiftUI

/// Owns the one Settings window. AppKit owns the frame, the title bar and the
/// standard buttons; SwiftUI supplies the panes, the toolbar and the title
/// through scene bridging.
@MainActor
public final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    /// The SwiftUI host, exposed so the window's bridging can be inspected.
    public let hosting: NSHostingController<SettingsView>

    /// The frame AppKit saves between launches.
    public static let frameAutosaveName = "SettingsWindow"

    public init(model: SettingsModel) {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: DesignTokens.Size.settingsWindow),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        hosting = NSHostingController(rootView: SettingsView(model: model))
        super.init(window: window)
        configure(window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Shows the single Settings window and brings the app forward.
    public func show() {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    private func configure(_ window: NSWindow) {
        window.identifier = NSUserInterfaceItemIdentifier("settings")
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        // A settings window accommodates its pane; it does not enter full
        // screen (HIG settings.md).
        window.collectionBehavior = [.fullScreenNone]
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .automatic

        hosting.sceneBridgingOptions = [.toolbars, .title]
        hosting.sizingOptions = []
        window.contentViewController = hosting
        window.setContentSize(DesignTokens.Size.settingsWindow)

        // Centre only the first time; later opens use AppKit's saved frame.
        if !window.setFrameUsingName(Self.frameAutosaveName) {
            window.center()
        }
        window.setFrameAutosaveName(Self.frameAutosaveName)
        window.delegate = self
    }
}
