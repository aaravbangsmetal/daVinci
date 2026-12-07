import AppKit

/// Turns key events into named actions. Only a chord that is currently bound
/// is consumed; every other event is returned unchanged so the terminal and
/// its program still receive it.
@MainActor
public final class ShortcutDispatcher {
    public var registry: ShortcutRegistry {
        didSet { pressedKeyCodes.removeAll() }
    }

    /// Called once for the first press of a bound chord. A repeat still gets
    /// consumed so a held shortcut cannot type into the program, but it does
    /// not fire the action repeatedly.
    public var handler: ((ShortcutAction) -> Void)?

    /// When this returns false every chord passes through untouched, for
    /// windows where shortcuts do not apply. `nil` means always active.
    public var isActive: (() -> Bool)?

    nonisolated(unsafe) private var monitor: Any?
    private var pressedKeyCodes: Set<UInt16> = []

    public init(registry: ShortcutRegistry = .defaults) {
        self.registry = registry
    }

    deinit {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    /// Install the app-wide local monitor. A local monitor sees an event
    /// before menu key equivalents or the first responder, so a physical
    /// binding wins regardless of the layout character AppKit would compute.
    public func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) {
            [weak self] event in
            guard let self else { return event }
            return self.handle(event) ? nil : event
        }
    }

    public func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        pressedKeyCodes.removeAll()
    }

    /// Returns true when the event belonged to a bound action and was used.
    @discardableResult
    public func handle(_ event: NSEvent) -> Bool {
        switch event.type {
        case .keyDown:
            guard isActive?() ?? true, !isComposing() else { return false }
            guard let binding = ShortcutBinding(event: event),
                  let action = registry.action(for: binding)
            else {
                return false
            }
            pressedKeyCodes.insert(event.keyCode)
            if !event.isARepeat {
                handler?(action)
            }
            return true

        case .keyUp:
            guard pressedKeyCodes.remove(event.keyCode) != nil else { return false }
            return true

        default:
            return false
        }
    }

    /// Candidate navigation and commit keys belong to the input method while
    /// a composition is open, even if the chord would otherwise be bound.
    private func isComposing() -> Bool {
        guard let responder = NSApp.keyWindow?.firstResponder as? NSTextInputClient else {
            return false
        }
        return responder.hasMarkedText()
    }
}
