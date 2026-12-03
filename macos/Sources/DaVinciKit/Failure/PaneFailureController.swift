import AppKit

/// Connects a pane's failure state to the overlay that reports it.
///
/// The controller owns no terminal content. Installing the overlay above a
/// terminal view leaves the view and its final output intact; the overlay
/// only adds the status text and the one action that state offers.
@MainActor
public final class PaneFailureController {
    public private(set) var state: PaneFailureState
    public let overlay: PaneFailureOverlay

    public var onRestart: (() -> Void)?
    public var onRestoreLayout: (() -> Void)?

    public init(
        state: PaneFailureState = .running,
        overlay: PaneFailureOverlay = PaneFailureOverlay()
    ) {
        self.state = state
        self.overlay = overlay
        overlay.onAction = { [weak self] action in
            self?.perform(action)
        }
        overlay.apply(state)
    }

    public var isFailureVisible: Bool {
        state.presentation.isVisible
    }

    public func setState(_ newState: PaneFailureState) {
        state = newState
        overlay.apply(newState)
    }

    /// Deterministic path used by the app test runner and UI automation.
    public func applyTestHook(_ hook: PaneFailureTestHook) {
        setState(.testHook(hook))
    }

    /// Add the overlay above `container` without replacing anything it draws.
    public func install(over container: NSView) {
        if overlay.superview !== container {
            overlay.removeFromSuperview()
            overlay.frame = overlay.frameForSuperview(bounds: container.bounds)
            container.addSubview(overlay, positioned: .above, relativeTo: nil)
        }
        overlay.apply(state)
    }

    private func perform(_ action: PaneFailureAction) {
        switch action {
        case .restart:
            onRestart?()
        case .restoreLayout:
            onRestoreLayout?()
        }
    }
}
