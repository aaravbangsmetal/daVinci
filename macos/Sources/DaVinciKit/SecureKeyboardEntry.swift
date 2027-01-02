import Carbon.HIToolbox
import Dispatch

/// One request per application. A system-wide enabled flag cannot tell us
/// whether this process owes a matching DisableSecureEventInput call.
@MainActor
final class SecureKeyboardEntry {
    typealias Retry = @MainActor @Sendable () -> Void
    private let schedule: (Double, @escaping Retry) -> Void
    private var generation: UInt = 0
    private let setInput: (Bool) -> Bool
    private(set) var requested = false
    private(set) var held = false
    private var lastTarget = false

    init(
        schedule: @escaping (Double, @escaping Retry) -> Void = { delay, retry in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { retry() }
        },
        setInput: @escaping (Bool) -> Bool = { enable in
            (enable ? EnableSecureEventInput() : DisableSecureEventInput()) == 0
        }
    ) {
        self.schedule = schedule
        self.setInput = setInput
    }

    func update(requested: Bool, active: Bool, terminalFocused: Bool) {
        let optingOut = self.requested && !requested
        self.requested = requested
        let target = requested && active && terminalFocused
        // Repeated AppKit updates must never drive retries at keyboard speed.
        guard target != lastTarget || optingOut else { return }
        lastTarget = target
        generation &+= 1
        if target {
            if !held { held = setInput(true) }
        } else {
            release(retries: Self.delays[...])
        }
    }

    func deactivate(terminating: Bool = false) {
        if terminating { requested = false }
        lastTarget = false
        generation &+= 1
        release(retries: terminating ? [] : Self.delays[...])
    }

    private static let delays = [0.1, 0.5, 2.0]

    private func release(retries: ArraySlice<Double>) {
        guard held else { return }
        if setInput(false) {
            held = false
            return
        }
        guard let delay = retries.first else { return }
        // A stale timer must not release a later terminal's request.
        let ticket = generation
        schedule(delay) { [weak self] in
            guard let self, self.generation == ticket, !self.lastTarget else { return }
            self.release(retries: retries.dropFirst())
        }
    }

    var title: String {
        if held && !lastTarget { return "Secure Keyboard Entry (Release Failed)" }
        if lastTarget && !held { return "Secure Keyboard Entry (Unavailable)" }
        if requested && !held { return "Secure Keyboard Entry (Paused)" }
        return "Secure Keyboard Entry"
    }
}
