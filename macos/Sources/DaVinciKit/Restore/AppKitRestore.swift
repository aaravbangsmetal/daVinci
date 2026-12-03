import AppKit
import CoreGraphics

/// Reads the displays the app can place windows on. A display's CoreGraphics
/// UUID survives relaunches and reconnects better than its index.
@MainActor
public enum ScreenGeometry {
    public static func screens() -> [RestoreScreen] {
        NSScreen.screens.compactMap { screen in
            guard let id = identifier(for: screen) else { return nil }
            return RestoreScreen(
                id: id,
                frame: rect(screen.frame),
                visibleFrame: rect(screen.visibleFrame)
            )
        }
    }

    public static func identifier(for screen: NSScreen) -> String? {
        guard let number = screen.deviceDescription[
            NSDeviceDescriptionKey("NSScreenNumber")
        ] as? NSNumber else {
            return nil
        }
        let displayID = CGDirectDisplayID(number.uint32Value)
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue()
        else {
            return nil
        }
        return CFUUIDCreateString(nil, uuid) as String
    }

    public static func rect(_ value: NSRect) -> RestoreRect {
        RestoreRect(
            x: Double(value.origin.x),
            y: Double(value.origin.y),
            width: Double(value.size.width),
            height: Double(value.size.height)
        )
    }

    public static func nsRect(_ value: RestoreRect) -> NSRect {
        NSRect(x: value.x, y: value.y, width: value.width, height: value.height)
    }
}

/// Converts between live windows and the saved frame file. Capturing and
/// applying both run on the main actor because they touch the window server.
@MainActor
public enum WindowFrameApplier {
    public static func savedFrame(
        of window: NSWindow,
        windowID: RestoreWindowID
    ) -> SavedWindowFrame {
        let screen = window.screen ?? NSScreen.main
        let screenID = screen.flatMap(ScreenGeometry.identifier(for:)) ?? ""
        return SavedWindowFrame(
            windowID: windowID,
            frame: ScreenGeometry.rect(window.frame),
            screenID: screenID,
            isFullScreen: window.styleMask.contains(.fullScreen)
        )
    }

    /// Restore a saved frame. The caller has already shown the window with its
    /// content at the given size; this only moves it and optionally enters
    /// full screen, letting macOS decide which Space displays it.
    public static func apply(
        _ saved: SavedWindowFrame,
        to window: NSWindow,
        screens: [RestoreScreen],
        fallbackScreenID: String?
    ) {
        let placement = WindowFrameRestorer.place(
            saved,
            screens: screens,
            fallbackScreenID: fallbackScreenID
        )
        let isFullScreen = window.styleMask.contains(.fullScreen)

        if isFullScreen, !placement.isFullScreen {
            window.toggleFullScreen(nil)
        }
        window.setFrame(ScreenGeometry.nsRect(placement.frame), display: false)
        if placement.isFullScreen, !isFullScreen {
            window.toggleFullScreen(nil)
        }
    }
}
