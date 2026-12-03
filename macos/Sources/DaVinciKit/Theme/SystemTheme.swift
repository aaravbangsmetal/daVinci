import AppKit

/// The appearance daVinci follows. This is only the light/dark axis; the
/// terminal palette and its program-facing scheme live beside the renderer.
public enum SystemTheme: String, Sendable {
    case light
    case dark

    public init(appearance: NSAppearance?) {
        let match = appearance?.bestMatch(from: [.darkAqua, .aqua])
        self = match == .darkAqua ? .dark : .light
    }
}

/// Tracks the application's effective appearance and reports one change per
/// actual switch. AppKit exposes the app's effective appearance through KVO,
/// not a notification, so a duplicate observation callback cannot reach the
/// terminal or a redraw twice.
@MainActor
public final class SystemThemeController: NSObject {
    public private(set) var theme: SystemTheme
    public var onChange: ((SystemTheme) -> Void)?

    private let provider: @MainActor () -> SystemTheme
    private var observation: NSKeyValueObservation?

    public init(
        provider: @escaping @MainActor () -> SystemTheme = { SystemTheme(appearance: NSApp?.effectiveAppearance) }
    ) {
        self.provider = provider
        self.theme = provider()
        super.init()
    }

    /// Observe the shared application. `refresh` remains available so tests
    /// and a manual appearance override drive the same one-change path.
    public func start() {
        guard observation == nil else { return }
        observation = NSApp?.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            MainActor.assumeIsolated {
                _ = self?.refresh()
            }
        }
        refresh()
    }

    public func stop() {
        observation?.invalidate()
        observation = nil
    }

    /// Re-read the provider. A no-op when the light/dark answer is unchanged.
    @discardableResult
    public func refresh() -> Bool {
        let next = provider()
        guard next != theme else { return false }
        theme = next
        onChange?(next)
        return true
    }
}
