import AppKit

/// Saves and restores a window's frame through the daemon's saved layout.
///
/// The daemon owns window identity and layout; this controller only remembers
/// where the app drew one window. It never asks the daemon to create or move a
/// pane, and a missing or corrupt frame file is an ordinary first launch.
@MainActor
public final class WindowRestorationController {
    public let store: WindowFrameStore
    public let windowID: RestoreWindowID
    public var isEnabled = true

    private weak var window: NSWindow?

    public init(
        store: WindowFrameStore,
        windowID: RestoreWindowID = RestoreWindowID("main")
    ) {
        self.store = store
        self.windowID = windowID
    }

    /// The frame file lives beside the rest of the app's private state, not in
    /// the daemon's layout directory.
    public static func defaultURL(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        ConfigFile.defaultURL(environment: environment)
            .deletingLastPathComponent()
            .appendingPathComponent("window-frames.json")
    }

    public static func defaultStore(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> WindowFrameStore {
        WindowFrameStore(storage: FileFrameStorage(url: defaultURL(environment: environment)))
    }

    public func attach(to window: NSWindow) {
        self.window = window
    }

    /// Apply the saved frame before the window is shown. Returns true when a
    /// saved frame was found and applied.
    @discardableResult
    public func restore(
        screens: [RestoreScreen] = ScreenGeometry.screens(),
        fallbackScreenID: String? = nil
    ) -> Bool {
        guard isEnabled, let window, let saved = matchingFrame() else { return false }
        WindowFrameApplier.apply(
            saved,
            to: window,
            screens: screens,
            fallbackScreenID: fallbackScreenID
        )
        return true
    }

    /// Capture the current frame and merge it into the frame file. Saving one
    /// window keeps every other window's frame.
    @discardableResult
    public func save() -> Bool {
        guard isEnabled, let window else { return false }
        return save(WindowFrameApplier.savedFrame(of: window, windowID: windowID))
    }

    /// Merge one already-captured frame. Exposed so a test can exercise the
    /// round trip without depending on the window server's screen identity.
    @discardableResult
    public func save(_ captured: SavedWindowFrame) -> Bool {
        guard isEnabled, captured.isFinite() else { return false }

        var frames = (try? store.load()) ?? []
        if let index = frames.firstIndex(where: { $0.windowID == windowID }) {
            frames[index] = captured
        } else {
            frames.append(captured)
        }
        return (try? store.save(frames)) != nil
    }

    private func matchingFrame() -> SavedWindowFrame? {
        guard let frames = try? store.load() else { return nil }
        return frames.first { $0.windowID == windowID } ?? frames.first
    }
}
