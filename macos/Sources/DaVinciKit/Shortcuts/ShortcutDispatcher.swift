import AppKit

/// Holds the few chords AppKit would route to the terminal before the menu
/// bar. Every other binding reaches its menu item as a key equivalent, so the
/// item can show the live binding.
@MainActor
public final class ShortcutDispatcher {
    /// The keys the terminal must not see first. Control-Tab moves the key
    /// view loop inside `NSWindow` before `NSMenu` matches a key equivalent,
    /// so Next Session and Previous Session would never fire from the menu.
    /// The monitor stays for exactly these keys and nothing else.
    private static let menuBeatingKeys: Set<ShortcutKey> = [.tab]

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

    /// Install the app-wide local monitor. It only intercepts
    /// `menuBeatingKeys`; all other chords fall through to the menu bar.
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
                  Self.menuBeatingKeys.contains(binding.key),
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
