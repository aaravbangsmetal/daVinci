import Carbon.HIToolbox

/// One request per application. A system-wide enabled flag cannot tell us
/// whether this process owes a matching DisableSecureEventInput call.
@MainActor
final class SecureKeyboardEntry {
    private let setInput: (Bool) -> Bool
    private(set) var requested = false
    private(set) var held = false
    private var lastTarget = false

    init(setInput: @escaping (Bool) -> Bool = { enable in
        (enable ? EnableSecureEventInput() : DisableSecureEventInput()) == 0
    }) {
        self.setInput = setInput
    }

    func update(requested: Bool, active: Bool, terminalFocused: Bool) {
        self.requested = requested
        let target = requested && active && terminalFocused
        // AppKit sends updates after every event. Retry a failed acquisition
        // on the next focus transition or toggle, never on each keystroke.
        defer { lastTarget = target }
        guard target != held, !target || !lastTarget else { return }
        if setInput(target) { held = target }
    }

    var title: String {
        if held && !lastTarget { return "Secure Keyboard Entry (Release Failed)" }
        if lastTarget && !held { return "Secure Keyboard Entry (Unavailable)" }
        if requested && !held { return "Secure Keyboard Entry (Paused)" }
        return "Secure Keyboard Entry"
    }
}
